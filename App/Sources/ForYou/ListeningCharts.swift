import Accessibility
import Charts
import DesignSystem
import SongbirdModels
import SwiftUI

/// Chart helpers for the listening pages. Every chart is one series in the accent, so a title names it and
/// there's no legend; touching a bar reads its value out above the chart, and VoiceOver gets an audio graph.
enum ListeningCharts {
    static func component(_ unit: ListeningStats.TimelineUnit) -> Calendar.Component {
        switch unit {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        }
    }

    /// A bucket's name in full, for readouts and VoiceOver.
    static func label(_ date: Date, unit: ListeningStats.TimelineUnit) -> String {
        switch unit {
        case .day: ListeningFormatting.day(date)
        case .week:
            String(localized: "Week of \(ListeningFormatting.date(date))", comment: "A week in the listening timeline.")
        case .month: ListeningFormatting.month(date, withYear: true)
        }
    }

    /// Day or week buckets folded into months, for the Recap's month chart.
    static func months(
        _ buckets: [ListeningStats.Bucket], unit: ListeningStats.TimelineUnit, calendar: Calendar = .current
    ) -> [ListeningStats.Bucket] {
        guard unit != .month else { return buckets }
        var months: [Date: ListeningStats.Bucket] = [:]
        for bucket in buckets {
            guard let month = calendar.dateInterval(of: .month, for: bucket.start)?.start else { continue }
            var total = months[month] ?? ListeningStats.Bucket(start: month, playCount: 0, time: nil)
            total.playCount += bucket.playCount
            if let time = bucket.time { total.time = (total.time ?? 0) + time }
            months[month] = total
        }
        return months.values.sorted { $0.start < $1.start }
    }

    static func hourLabel(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return ListeningFormatting.hour(min(23, max(0, Int(value.rounded()))))
    }
}

/// Plays over time as bars, one per day, week or month.
struct ListeningTimelineChart: View {
    let buckets: [ListeningStats.Bucket]
    let unit: ListeningStats.TimelineUnit
    var height: CGFloat = 168
    @State private var selection: Date?
    @Environment(\.calendar) private var calendar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let selected = selectedBucket
        let peak = buckets.max { $0.playCount < $1.playCount }
        let shown = selected ?? peak
        VStack(alignment: .leading, spacing: 10) {
            ListeningChartReadout(
                value: shown.map { ListeningFormatting.plays($0.playCount) } ?? " ",
                detail: shown.map { bucket in
                    let label = ListeningCharts.label(bucket.start, unit: unit)
                    return selected == nil
                        ? String(localized: "Most: \(label)", comment: "The busiest day or month in a listening chart.")
                        : label
                } ?? ""
            )
            .animation(reduceMotion ? nil : SongbirdMotion.small, value: shown?.start)
            Chart(buckets, id: \.start) { bucket in
                BarMark(
                    x: .value("Date", bucket.start, unit: ListeningCharts.component(unit)),
                    y: .value("Plays", bucket.playCount),
                    width: buckets.count <= 14 ? .fixed(18) : .ratio(0.7)
                )
                .cornerRadius(3)
                .foregroundStyle(
                    SongbirdColor.accent.opacity(selected == nil || selected?.start == bucket.start ? 1 : 0.35))
            }
            .chartXSelection(value: $selection)
            .chartXAxis {
                AxisMarks(values: axis.values) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: axis.format, centered: axis.centered)
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .frame(height: height)
            .accessibilityChartDescriptor(ListeningTimelineDescriptor(buckets: buckets, unit: unit))
        }
    }

    private var selectedBucket: ListeningStats.Bucket? {
        guard let selection else { return nil }
        let component = ListeningCharts.component(unit)
        return buckets.first { calendar.isDate($0.start, equalTo: selection, toGranularity: component) }
    }

    /// Labels that fit a phone's width for the period on show.
    private var axis: (values: AxisMarkValues, format: Date.FormatStyle, centered: Bool) {
        let span = (buckets.last?.start ?? .now).timeIntervalSince(buckets.first?.start ?? .now)
        let dates = Date.FormatStyle.dateTime
        switch unit {
        case .month:
            if span > 400 * 86_400 {
                return (AxisMarkValues.stride(by: .year), dates.year(), false)
            }
            return (AxisMarkValues.stride(by: .month), dates.month(.narrow), true)
        case .day where buckets.count <= 8:
            return (AxisMarkValues.stride(by: .day), dates.weekday(.abbreviated), true)
        case .day, .week:
            if span > 62 * 86_400 {
                return (AxisMarkValues.stride(by: .month, count: 2), dates.month(.abbreviated), false)
            }
            return (AxisMarkValues.automatic(desiredCount: 4), dates.month(.abbreviated).day(), false)
        }
    }
}

/// Plays in each hour of the day.
struct ListeningHourChart: View {
    let hours: [Int]
    var height: CGFloat = 140
    @State private var selection: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Hour: Identifiable {
        let hour: Int
        let playCount: Int
        var id: Int { hour }
    }

    var body: some View {
        let entries = hours.prefix(24).enumerated().map { Hour(hour: $0.offset, playCount: $0.element) }
        let selected = selection.map { min(23, max(0, Int($0))) }
        let peak = entries.max { $0.playCount < $1.playCount }
        let shown = selected.flatMap { hour in entries.first { $0.hour == hour } } ?? peak
        VStack(alignment: .leading, spacing: 10) {
            ListeningChartReadout(
                value: shown.map { ListeningFormatting.plays($0.playCount) } ?? " ",
                detail: shown.map { entry in
                    let hour = ListeningFormatting.hour(entry.hour)
                    return selected == nil
                        ? String(localized: "Most: around \(hour)", comment: "The busiest hour in the listening chart.")
                        : hour
                } ?? ""
            )
            .animation(reduceMotion ? nil : SongbirdMotion.small, value: shown?.hour)
            Chart(entries) { entry in
                BarMark(
                    xStart: .value("Hour", Double(entry.hour) + 0.15),
                    xEnd: .value("Hour", Double(entry.hour) + 0.85),
                    y: .value("Plays", entry.playCount)
                )
                .cornerRadius(2)
                .foregroundStyle(SongbirdColor.accent.opacity(selected == nil || selected == entry.hour ? 1 : 0.35))
            }
            .chartXScale(domain: 0.0...24.0)
            .chartXSelection(value: $selection)
            .chartXAxis {
                AxisMarks(values: [0.0, 6.0, 12.0, 18.0]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        Text(ListeningCharts.hourLabel(value.as(Double.self)))
                    }
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .frame(height: height)
            .accessibilityChartDescriptor(ListeningHourDescriptor(hours: entries.map(\.playCount)))
        }
    }
}

/// A small line of plays over time, for the For You card; the numbers beside it say the same for VoiceOver.
struct ListeningSparkline: View {
    let buckets: [ListeningStats.Bucket]

    var body: some View {
        Chart(buckets, id: \.start) { bucket in
            AreaMark(x: .value("Date", bucket.start), y: .value("Plays", bucket.playCount))
                .interpolationMethod(.monotone)
                .foregroundStyle(SongbirdColor.accent.opacity(0.1))
            LineMark(x: .value("Date", bucket.start), y: .value("Plays", bucket.playCount))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(SongbirdColor.accent)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .accessibilityHidden(true)
    }
}

/// The readout above a chart: the value under the finger, or the busiest bar when nothing is touched.
private struct ListeningChartReadout: View {
    let value: String
    let detail: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            Text(value)
                .font(.headline)
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.8)
        }
        .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The chart itself carries the values for VoiceOver.
        .accessibilityHidden(true)
    }
}

private struct ListeningTimelineDescriptor: AXChartDescriptorRepresentable {
    let buckets: [ListeningStats.Bucket]
    let unit: ListeningStats.TimelineUnit

    func makeChartDescriptor() -> AXChartDescriptor {
        let labels = buckets.map { ListeningCharts.label($0.start, unit: unit) }
        let peak = buckets.max { $0.playCount < $1.playCount }
        let total = buckets.reduce(0) { $0 + $1.playCount }
        let title =
            switch unit {
            case .day: String(localized: "Plays by day")
            case .week: String(localized: "Plays by week")
            case .month: String(localized: "Plays by month")
            }
        let summary = peak.map {
            String(
                localized:
                    "\(ListeningFormatting.plays(total)) in all. The most were \(ListeningCharts.label($0.start, unit: unit)), with \(ListeningFormatting.plays($0.playCount))."
            )
        }
        let xAxis = AXCategoricalDataAxisDescriptor(title: String(localized: "Date"), categoryOrder: labels)
        let yAxis = AXNumericDataAxisDescriptor(
            title: String(localized: "Plays"), range: 0...Double(max(1, peak?.playCount ?? 0)), gridlinePositions: []
        ) { value in
            ListeningFormatting.plays(value.isFinite ? Int(max(0, value).rounded()) : 0)
        }
        let series = AXDataSeriesDescriptor(
            name: title, isContinuous: false,
            dataPoints: zip(labels, buckets).map { AXDataPoint(x: $0.0, y: Double($0.1.playCount)) }
        )
        return AXChartDescriptor(
            title: title, summary: summary, xAxis: xAxis, yAxis: yAxis, additionalAxes: [], series: [series]
        )
    }
}

private struct ListeningHourDescriptor: AXChartDescriptorRepresentable {
    let hours: [Int]

    func makeChartDescriptor() -> AXChartDescriptor {
        let labels = hours.indices.map { ListeningFormatting.hour($0) }
        let peakCount = hours.max() ?? 0
        let title = String(localized: "Plays by hour of the day")
        let summary = hours.firstIndex(of: peakCount).flatMap { hour in
            peakCount > 0
                ? String(
                    localized:
                        "You play the most around \(ListeningFormatting.hour(hour)), with \(ListeningFormatting.plays(peakCount))."
                )
                : nil
        }
        let xAxis = AXCategoricalDataAxisDescriptor(title: String(localized: "Hour"), categoryOrder: labels)
        let yAxis = AXNumericDataAxisDescriptor(
            title: String(localized: "Plays"), range: 0...Double(max(1, peakCount)), gridlinePositions: []
        ) { value in
            ListeningFormatting.plays(value.isFinite ? Int(max(0, value).rounded()) : 0)
        }
        let series = AXDataSeriesDescriptor(
            name: title, isContinuous: false,
            dataPoints: zip(labels, hours).map { AXDataPoint(x: $0.0, y: Double($0.1)) }
        )
        return AXChartDescriptor(
            title: title, summary: summary, xAxis: xAxis, yAxis: yAxis, additionalAxes: [], series: [series]
        )
    }
}
