import SwiftUI
import Charts

enum StatisticsDestination: Hashable {
    case day(Date?), garden, forecast, details, achievements, typedAnswers
}

struct StatisticsView: View {
    @Bindable var store: StudyStore
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ScrollView {
                StatisticsContent(store: store) { stats in
                    VStack(alignment: .leading, spacing: 16) {
                        TodaySection(store: store, stats: stats)
                        RecentStudyWeek(stats: stats)
                        GardenPreview(store: store, groups: stats.growth)
                        if let tomorrow = stats.scheduledDays.dropFirst().first {
                            NavigationLink(value: StatisticsDestination.forecast) {
                                HStack {
                                    Label("明日の復習予定", systemImage: "calendar")
                                    Spacer()
                                    Text("\(tomorrow.scheduled)枚").fontWeight(.semibold)
                                    dashboardChevron
                                }
                                .dashboardPanel()
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboardForecast")
                        }
                        if let insight = stats.insights[7]?.first {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("記録からの気づき").font(.headline)
                                StudyInsightLink(store: store, insight: insight)
                            }.dashboardPanel()
                        }
                        VStack(spacing: 0) {
                            NavigationLink(value: StatisticsDestination.achievements) {
                                HStack {
                                    Label("達成履歴", systemImage: "medal")
                                    Spacer()
                                    Text("全デッキ").font(.caption).foregroundStyle(.secondary)
                                    dashboardChevron
                                }.frame(minHeight: 48).contentShape(Rectangle())
                            }.accessibilityIdentifier("dashboardAchievements")
                            Divider()
                            NavigationLink(value: StatisticsDestination.typedAnswers) {
                                HStack {
                                    Label("保存したタイピング回答", systemImage: "keyboard")
                                    Spacer()
                                    dashboardChevron
                                }.frame(minHeight: 48).contentShape(Rectangle())
                            }.accessibilityIdentifier("typedAnswerHistory")
                        }
                        .buttonStyle(.plain)
                        .dashboardPanel(vertical: 4)
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("記録")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $store.showingAchievementHistory) { AchievementHistoryView(store: store) }
            .navigationDestination(for: StatisticsDestination.self) { destination in
                switch destination {
                case .details: StatisticsDetailsView(store: store)
                case .achievements: AchievementHistoryView(store: store)
                case .typedAnswers: TypedAnswerHistoryView(store: store)
                case .day(let date):
                    StatisticsBreakdown(store: store, title: "日ごとの記録") { stats in
                        StudyCalendarSection(store: store, stats: stats, selected: date)
                    }
                case .garden:
                    StatisticsBreakdown(store: store, title: "記憶の庭") { stats in
                        MemoryGrowthSection(store: store, groups: stats.growth)
                        MemoryInsightsSection(store: store, stats: stats)
                    }
                case .forecast:
                    StatisticsBreakdown(store: store, title: "復習予定") { stats in
                        DashboardForecastSection(store: store, stats: stats)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("更新", systemImage: "arrow.clockwise") { store.refreshStatistics() }
                        .disabled(store.statisticsLoading)
                }
                ToolbarItem(placement: .topBarTrailing) { StatisticsScopeButton(store: store) }
            }
        }
        // MainTabs refreshes on tab changes. Keep the boundary watcher alive in
        // the drill-downs too, without reloading the report on every back tap.
        .task(id: store.selectedTab) {
            guard store.selectedTab == 2 else { return }
            if store.statistics == nil && !store.statisticsLoading { store.refreshStatistics() }
            var key = boundary
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                if key != boundary { key = boundary; store.refreshStatistics() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && store.selectedTab == 2 { store.refreshStatistics() }
        }
    }

    private var boundary: String {
        AchievementProgress.dayKey(store.clock(), calendar: .current, startHour: store.settings.dayStartHour) + TimeZone.current.identifier
    }
}

private struct StatisticsContent<Content: View>: View {
    let store: StudyStore
    @ViewBuilder let content: (StudyStatistics) -> Content

    var body: some View {
        if store.statisticsLoading {
            ProgressView("記録を集計しています…").frame(maxWidth: .infinity, minHeight: 160)
        } else if let error = store.statisticsError {
            ContentUnavailableView("記録を集計できません", systemImage: "exclamationmark.triangle", description: Text(error))
            Button("再試行") { store.refreshStatistics() }
        } else if let stats = store.statistics {
            content(stats)
        }
    }
}

private struct StatisticsBreakdown<Content: View>: View {
    let store: StudyStore
    let title: String
    @ViewBuilder let content: (StudyStatistics) -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(store.statisticsScopeDescription).font(.footnote).foregroundStyle(.secondary)
                StatisticsContent(store: store, content: content)
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension StudyStore {
    fileprivate func statisticsTagNames(in scope: LearningScope) -> [String] {
        scope.tagIDs.map { id in tags.first { $0.id == id }?.name ?? "削除済みタグ" }
    }

    var statisticsScopeDescription: String {
        let deck = statisticsScope.deckID.map { id in
            decks.first { $0.id == id }.map { $0.name + "（子デッキを含む）" } ?? "削除済みデッキ"
        } ?? "全デッキ"
        guard !statisticsScope.tagIDs.isEmpty else { return deck }
        let names = statisticsTagNames(in: statisticsScope)
        return deck + " · " + names.joined(separator: "、") + "（すべてを含む）"
    }
}

struct StatisticsScopeButton: View {
    let store: StudyStore
    @State private var showing = false

    private var title: String {
        let scope = store.statisticsScope
        let deck = scope.deckID.map { id in store.decks.first { $0.id == id }?.shortName ?? "削除済みデッキ" }
        if scope.tagIDs.isEmpty { return deck ?? "全デッキ" }
        let missingTag = scope.tagIDs.contains { id in !store.tags.contains { $0.id == id } }
        let tags = missingTag ? "削除済みタグあり" : "タグ\(scope.tagIDs.count)件"
        return deck.map { $0 + " · " + tags } ?? tags
    }

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease")
                Text(title).font(.subheadline).lineLimit(1).truncationMode(.middle).frame(maxWidth: 120)
            }.fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityLabel("記録の対象、" + store.statisticsScopeDescription)
        .accessibilityIdentifier("dashboardScope")
        .sheet(isPresented: $showing) { StatisticsScopeSheet(store: store) }
    }
}

private struct StatisticsScopeSheet: View {
    let store: StudyStore
    @State private var draft: LearningScope
    @Environment(\.dismiss) private var dismiss

    init(store: StudyStore) {
        self.store = store
        _draft = State(initialValue: store.statisticsScope)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DeckSelectionField("デッキ", decks: store.decks, selection: $draft.deckID, nilTitle: "全デッキ", includesDescendants: true)
                        .accessibilityIdentifier("dashboardDeck")
                    NavigationLink {
                        ContextualTagScopeSheet(store: store, scope: $draft)
                    } label: {
                        let names = store.statisticsTagNames(in: draft)
                        LabeledContent("タグ", value: names.isEmpty ? "すべて" : names.joined(separator: "、"))
                    }.accessibilityIdentifier("dashboardTags")
                    if draft != LearningScope() {
                        Button("絞り込みを解除") { draft = LearningScope() }
                    }
                } footer: {
                    Text("子デッキも含め、選択したタグをすべて持つカードが対象です。ホームの学習範囲は変わりません。")
                }
            }
            .navigationTitle("記録の対象")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("適用") {
                        if draft != store.statisticsScope { store.updateStatisticsScope(draft) }
                        dismiss()
                    }.accessibilityIdentifier("applyDashboardScope")
                }
            }
        }
    }
}

private var dashboardChevron: some View {
    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
}

private extension View {
    func dashboardPanel(vertical: CGFloat = 16) -> some View {
        self.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, vertical)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
            .contentShape(RoundedRectangle(cornerRadius: 20))
    }
}

extension StatisticsBucket {
    var answerTime: String {
        if durationMs > 0 && durationMs < 1_000 { return "1秒未満" }
        let seconds = durationMs / 1_000
        if seconds < 60 { return "\(seconds)秒" }
        if seconds < 3_600 { return seconds % 60 == 0 ? "\(seconds / 60)分" : "\(seconds / 60)分\(seconds % 60)秒" }
        return "\(seconds / 3_600)時間\(seconds / 60 % 60)分"
    }
}

private struct TodaySection: View {
    let store: StudyStore
    let stats: StudyStatistics

    var body: some View {
        if let today = stats.days.first {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("今日の記録").font(.headline)
                    Spacer()
                    Text("回答\(today.answers)回").font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("todayAnswerCount")
                }
                NavigationLink(value: StatisticsDestination.day(nil)) {
                    HStack(spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(today.cards.formatted()).font(.system(size: 44, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.accentColor)
                            Text("枚").font(.headline)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("回答時間").font(.caption).foregroundStyle(.secondary)
                            Text(today.answerTime).font(.headline).monospacedDigit()
                        }
                        dashboardChevron
                    }.frame(maxWidth: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("dashboardSummary")
                if store.statisticsScope == LearningScope(), let progress = stats.achievements?.progress {
                    HStack {
                        Label("\(progress.currentStreak)日連続", systemImage: "flame.fill")
                        Spacer()
                        if let goal = store.settings.dailyGoal, goal > 0 {
                            Text(progress.uniqueCardsToday >= goal ? "目標達成 · \(goal)枚" : "目標まであと\(goal - progress.uniqueCardsToday)枚")
                        } else {
                            Text("学習目標はオフ").foregroundStyle(.secondary)
                        }
                    }.font(.subheadline.weight(.medium))
                    if let goal = store.settings.dailyGoal, goal > 0 {
                        ProgressView(value: Double(min(goal, progress.uniqueCardsToday)), total: Double(goal))
                            .accessibilityLabel("今日の目標")
                            .accessibilityValue("\(goal)枚のうち\(progress.uniqueCardsToday)枚")
                    }
                } else if store.statisticsScope != LearningScope() {
                    Text(store.statisticsScopeDescription).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .dashboardPanel()
        }
    }
}

private struct RecentStudyWeek: View {
    let stats: StudyStatistics
    private var days: [StatisticsBucket] { Array(stats.days.prefix(7).reversed()) }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("直近7日間の学習枚数").font(.headline)
                Spacer()
                NavigationLink(value: StatisticsDestination.details) {
                    HStack(spacing: 4) {
                        Text("詳細").font(.subheadline)
                        Image(systemName: "chevron.right").font(.caption)
                    }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("openStatisticsDetails")
            }
            if stats.dashboardPeriods[0]?.answers == 0 {
                Text("学習すると、日ごとの枚数がここに表示されます。")
                    .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let peak = max(1, days.map(\.cards).max() ?? 0)
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(days) { day in
                        let today = day.date == stats.days.first?.date
                        NavigationLink(value: StatisticsDestination.day(day.date)) {
                            VStack(spacing: 5) {
                                Text(day.cards.formatted()).font(.caption.weight(.semibold)).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.75)
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(Color.accentColor.opacity(today ? 1 : 0.5))
                                    .frame(width: 18, height: 56 * CGFloat(day.cards) / CGFloat(peak))
                                    .frame(height: 56, alignment: .bottom)
                                Text(today ? "今日" : day.date.formatted(.dateTime.weekday(.abbreviated)))
                                    .font(.caption).foregroundStyle(today ? Color.accentColor : .secondary)
                            }
                            .frame(maxWidth: .infinity).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(day.date.formatted(.dateTime.month().day()) + "、\(day.cards)枚")
                        .accessibilityIdentifier("studyDay-\(Calendar.current.component(.day, from: day.date))")
                    }
                }
            }
        }
        .dashboardPanel(vertical: 12)
    }
}

private struct GardenPreview: View {
    let store: StudyStore
    let groups: [MemoryGrowthGroup]

    var body: some View {
        NavigationLink(value: StatisticsDestination.garden) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("記憶の庭").font(.headline)
                    Spacer()
                    Text("長期定着（推定）\(groups.first { $0.stage == .flower }?.cards.count ?? 0)枚")
                        .font(.subheadline).foregroundStyle(.secondary)
                    dashboardChevron
                }
                MemoryGardenPlot(store: store, groups: groups, height: 110)
            }.dashboardPanel()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("dashboardGarden")
    }
}

struct DashboardCard<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title3.bold()).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            content
        }
        .dashboardPanel()
    }
}

struct StudyCalendarSection: View {
    let store: StudyStore
    let stats: StudyStatistics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: Date?
    private var calendar: Calendar { .current }
    private var today: Date { stats.days.first?.date ?? store.clock() }
    private var selectedDate: Date { selected ?? today }
    private var monthStart: Date { calendar.dateInterval(of: .month, for: selectedDate)!.start }

    init(store: StudyStore, stats: StudyStatistics, selected: Date?) {
        self.store = store
        self.stats = stats
        _selected = State(initialValue: selected)
    }

    private func bucket(for date: Date) -> StatisticsBucket? {
        // calendarDays is keyed by the configured study-day boundary, not midnight.
        guard let key = calendar.date(bySettingHour: store.settings.dayStartHour, minute: 0, second: 0, of: date) else { return nil }
        return stats.calendarDays[key]
    }

    private var dates: [Date] {
        let count = calendar.range(of: .day, in: .month, for: monthStart)!.count
        return (0..<count).map { calendar.date(byAdding: .day, value: $0, to: monthStart)! }
    }
    private var leading: Int { (calendar.component(.weekday, from: monthStart) - calendar.firstWeekday + 7) % 7 }
    var body: some View {
        let bucket = bucket(for: selectedDate)
        DashboardCard(title: selectedDate.formatted(.dateTime.year().month().day()) + "の記録",
                      subtitle: "学習日は\(store.settings.dayStartHour)時に切り替わります。") {
            VStack(alignment: .leading, spacing: 10) {
                if let bucket {
                    HStack {
                        Text("\(bucket.cards)枚").font(.title2.bold())
                        Spacer()
                        Text("回答\(bucket.answers)回 · \(bucket.answerTime)").font(.subheadline)
                    }
                    Text("新規の回答 \(bucket.newAnswers)回 · 復習の回答 \(bucket.reviewAnswers)回").font(.subheadline)
                    HStack {
                        ForEach(ReviewGrade.allCases, id: \.self) { grade in
                            VStack(spacing: 4) {
                                Text(String(describing: grade).capitalized).font(.caption).foregroundStyle(.secondary)
                                Text("\(bucket.ratings[grade, default: 0])回").font(.subheadline.weight(.semibold))
                            }.frame(maxWidth: .infinity)
                        }
                    }
                    Text("同じカードに複数回答しても、学習枚数は1枚です。時間は回答時間の合計です。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("この日に学習した記録はありません。").foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("calendarDetails")
        }
        DashboardCard(title: "月間カレンダー", subtitle: "日付を選ぶと上の内訳が切り替わります。") {
            HStack {
                Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(RoundedRectangle(cornerRadius: 10)) }.accessibilityLabel("前の月")
                Spacer()
                Text(monthStart.formatted(.dateTime.year().month())).font(.headline)
                Spacer()
                Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(RoundedRectangle(cornerRadius: 10)) }
                    .accessibilityLabel("次の月").disabled(calendar.isDate(monthStart, equalTo: today, toGranularity: .month))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
                ForEach(0..<7, id: \.self) { index in
                    Text(calendar.veryShortWeekdaySymbols[(index + calendar.firstWeekday - 1) % 7]).font(.caption).foregroundStyle(.secondary)
                }
                // Keep placeholder IDs distinct from the weekday labels above.
                ForEach((-leading)..<0, id: \.self) { _ in Color.clear.frame(height: 44) }
                ForEach(dates, id: \.self) { date in
                    dayCell(date)
                }
            }
            Text("薄い → 濃い：回答数 0 / 1–9 / 10–29 / 30以上")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
    private func dayCell(_ date: Date) -> some View {
        let entry = bucket(for: date)
        let answers = entry?.answers ?? 0
        let chosen = calendar.isDate(date, inSameDayAs: selectedDate)
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { selected = date }
            store.haptics.play(.swipeReady, mode: store.settings.hapticsMode)
        } label: {
            Text("\(calendar.component(.day, from: date))")
                .font(.subheadline.weight(chosen ? .bold : .regular)).foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(answers == 0 ? Color(.tertiarySystemFill) : Color.teal.opacity(answers < 10 ? 0.18 : answers < 30 ? 0.38 : 0.65), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(chosen ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).disabled(calendar.startOfDay(for: date) > calendar.startOfDay(for: today))
            .accessibilityLabel(date.formatted(.dateTime.year().month().day()) + "、\(answers)回答、\(entry?.cards ?? 0)枚")
            .accessibilityAddTraits(chosen ? [.isSelected] : [])
            .accessibilityIdentifier("calendarDay-\(calendar.component(.day, from: date))")
    }
    private func move(_ offset: Int) {
        selected = calendar.date(byAdding: .month, value: offset, to: monthStart)
        store.haptics.play(.swipeReady, mode: store.settings.hapticsMode)
    }
}

struct DashboardForecastSection: View {
    let store: StudyStore
    let stats: StudyStatistics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var days = 7
    @State private var selection: Date?
    private var displayed: [ForecastDay] { Array(stats.scheduledDays.prefix(days)) }
    private var chosen: ForecastDay? {
        selection.flatMap { date in displayed.first { $0.start <= date && date < $0.end } } ?? displayed.first
    }
    var body: some View {
        DashboardCard(title: "これからの復習", subtitle: "現在保存されている期日 · 選択中の対象") {
            Picker("これからの期間", selection: $days) { Text("次の7日間").tag(7); Text("次の30日間").tag(30) }
                .pickerStyle(.segmented).accessibilityIdentifier("dashboardForecastPeriod")
            Text("\(displayed.reduce(0) { $0 + $1.scheduled })枚の予定").font(.title2.bold())
            Chart(displayed) { day in
                BarMark(x: .value("学習日", day.start, unit: .day), y: .value("保存済み期日", day.scheduled))
                    .foregroundStyle(chosen?.id == day.id ? Color.accentColor : Color.teal.opacity(0.45))
                    .accessibilityLabel(day.start.formatted(.dateTime.month().day()))
                    .accessibilityValue("\(day.scheduled)枚" + (chosen?.id == day.id ? "、選択中" : ""))
            }
            .chartXSelection(value: $selection)
            .frame(height: 150)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: days)
            if let chosen {
                Text(chosen.start.formatted(.dateTime.month().day()) + " · \(chosen.scheduled)枚")
                    .font(.headline).accessibilityIdentifier("forecastSelection")
            }
            // Buttons provide the same selection to VoiceOver and simple taps.
            ScrollView(.horizontal) {
                HStack {
                    ForEach(displayed) { day in
                        Button { selection = day.start } label: {
                            Text(day.start.formatted(.dateTime.month().day()) + " \(day.scheduled)枚")
                                .font(.caption).padding(.horizontal, 12).frame(minHeight: 44)
                                .background(chosen?.id == day.id ? Color.accentColor.opacity(0.15) : Color(.tertiarySystemFill), in: Capsule())
                                .contentShape(Capsule())
                        }.accessibilityAddTraits(chosen?.id == day.id ? [.isSelected] : [])
                            .accessibilityIdentifier("forecastDay-\(displayed.firstIndex(where: { $0.id == day.id }) ?? 0)")
                    }
                }
            }.scrollIndicators(.hidden)
            Text("期限超過は今日に含めます。当日非表示のカードは再表示できる日以降に数え、停止・休止は除きます。将来の回答による追加復習は含みません。")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("条件付きの予測は全デッキから始まります。記録のデッキ・タグ条件は引き継ぎません。")
                .font(.footnote).foregroundStyle(.secondary)
            NavigationLink { ReviewForecastView(store: store) } label: {
                Label("条件付きの回答見込み・学習計画", systemImage: "arrow.up.right")
            }.accessibilityIdentifier("openReviewForecast")
        }
        .onChange(of: days) { _, _ in selection = nil }
        .onChange(of: selection) { _, _ in store.haptics.play(.swipeReady, mode: store.settings.hapticsMode) }
    }
}

struct MemoryInsightsSection: View {
    let store: StudyStore
    let stats: StudyStatistics
    var body: some View {
        DashboardCard(title: "記憶のコンディション", subtitle: "現在の推定と、過去の実測 · 選択中の対象") {
            NavigationLink { MemoryAnalysisView(store: store) } label: {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("思い出せる可能性（現在の推定）", value: stats.meanRetrievability.map { $0.formatted(.percent.precision(.fractionLength(1))) } ?? "—")
                    if let report = stats.memory {
                        ForEach(Array(report.distributions.prefix(2))) { distribution in
                            LabeledContent(distribution.id, value: distribution.median.map { $0.formatted(.number.precision(.fractionLength(1))) + distribution.unit } ?? "—")
                        }
                        if let observed = report.retention.first(where: { $0.days == 30 }) {
                            LabeledContent("実際の保持率（過去30日）", value: observed.rate.map { $0.formatted(.percent.precision(.fractionLength(1))) } ?? "—")
                            Text("\(observed.trials)試行 · 長期Reviewの最初の評価／カード／学習日").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Label("分布・定義・根拠カードを見る", systemImage: "arrow.up.right").font(.subheadline).foregroundStyle(Color.accentColor)
                }.font(.subheadline).foregroundStyle(.primary)
            }.buttonStyle(.plain).accessibilityIdentifier("openMemoryAnalysis")
            Text("安定度・覚えにくさは中央値。想起確率はFSRS推定、保持率は保存済み評価からの実測です。試行なしは「—」。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct StudyInsightLink: View {
    let store: StudyStore
    let insight: StudyInsight
    var inList = false

    var body: some View {
        let scope = insight.global ? "全デッキ共通・タグ絞り込みなし" : store.statisticsScopeDescription
        NavigationLink {
            StudyInsightEvidenceView(store: store, insight: insight, scope: scope)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: insight.icon).foregroundStyle(Color.accentColor).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(insight.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(insight.explanation).font(.footnote).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !inList { dashboardChevron }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("insight-" + insight.id)
    }
}

struct StudyInsightEvidenceView: View {
    let store: StudyStore
    let insight: StudyInsight
    let scope: String
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DashboardCard(title: insight.title, subtitle: scope) {
                    Text(insight.explanation)
                    let exclusive = insight.rule == .volume || insight.rule == .forecastPeak
                    Text("参考期間 " + insight.start.formatted(.dateTime.year().month().day().hour().minute()) + "〜" + insight.end.formatted(.dateTime.year().month().day().hour().minute()) + (exclusive ? "未満" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                    Text("タップ時の集計結果です。最新の結果は記録画面の更新で確認できます。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                evidence
                DisclosureGroup("気づきの選び方") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("概要には原則1件を表示します。ほかの候補は学習の詳細で確認できます。")
                        Text("当日の連続学習の節目、週の半数以上が1日に集中する7枚以上の復習、目標と10ポイント以上離れた実測保持率、学習枚数の増加、その他の復習の偏り、その他の実測保持率の順に表示します。")
                        Text("復習の偏りは1日に2枚以上、かつ7日間の平均の2倍以上ある場合です。同数なら早い日を選びます。保持率と目標は表示した整数の割合で比べます。")
                    }.padding(.top, 8).font(.footnote).foregroundStyle(.secondary)
                }.font(.subheadline)
            }.padding(20)
        }.background(Color(.systemGroupedBackground)).navigationTitle("気づきの根拠").navigationBarTitleDisplayMode(.inline)
    }
    @ViewBuilder private var evidence: some View {
        switch insight.evidence {
        case .volume(let comparison):
            DashboardCard(title: "同じ長さの期間で比較", subtitle: "各期間で学習した異なるカードの枚数") {
                Chart {
                    BarMark(x: .value("期間", "前の期間"), y: .value("枚数", comparison.previous))
                    BarMark(x: .value("期間", "直近の期間"), y: .value("枚数", comparison.recent)).foregroundStyle(.teal)
                }.frame(height: 180)
                Text("前の期間：\(comparison.previous)枚（" + interval(comparison.previousStart, comparison.recentStart) + "）")
                Text("直近の期間：\(comparison.recent)枚（" + interval(comparison.recentStart, comparison.end) + "）")
                Text("各期間で同じカードへの回答は1枚と数えます。今日の未完了の学習日は除外し、前の期間の初日かそれ以前から記録がある場合だけ比較します。記録の削除後は残っている記録で再集計します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .forecast(let days, let peak):
            DashboardCard(title: "次の7日間の保存済み期日", subtitle: "停止カード・休止デッキを除外") {
                Chart(days) { day in
                    BarMark(x: .value("学習日", day.start, unit: .day), y: .value("枚数", day.scheduled))
                        .foregroundStyle(day.start == peak ? Color.accentColor : .teal)
                }.frame(height: 180)
                ForEach(days) { day in
                    Text(day.start.formatted(.dateTime.month().day()) + "：\(day.scheduled)枚" + (day.start == peak ? "（最多）" : ""))
                }
                Text("期限超過は今日に含みます。将来の回答による追加復習は含みません。同数の最多日は最初の日を表示します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .retention(let retention, let target):
            DashboardCard(title: "実測と設定目標", subtitle: "過去\(retention.days)日・\(retention.trials)対象試行") {
                Chart {
                    BarMark(x: .value("種類", "実測"), y: .value("割合", retention.rate ?? 0)).foregroundStyle(.teal)
                    BarMark(x: .value("種類", "設定目標"), y: .value("割合", target))
                }.chartYScale(domain: 0...1).frame(height: 180)
                Text("成功：\(retention.successes) / \(retention.trials)試行・対象カード\(retention.cardIDs.count)枚")
                Text("回答前がReview状態の、各カード・学習日の最初の回答だけが対象です。Hard / Good / Easyを成功とし、Againを含む全対象試行が分母です。20試行未満、目標が複数ある場合や現在の目標を特定できない回答がある場合は比較しません。目標は現在の設定で、過去の設定やFSRS推定値ではありません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .streak(let days, let cards, let date):
            DashboardCard(title: "連続学習の節目", subtitle: "全デッキ共通") {
                Text("\(days)日連続・" + date.formatted(.dateTime.month().day()) + "は\(cards)枚")
                Text("1回以上の保存済み回答がある学習日を連続で数えます。今日も学習し、3 / 7 / 14 / 30 / 100日になった当日に、絞り込みをしていないときだけ表示します。Undo・削除後は残る回答で再集計します。")
                    .font(.caption).foregroundStyle(.secondary)
                NavigationLink("日ごとの回答・達成履歴を確認") { AchievementHistoryView(store: store) }
            }
        }
    }
    private func interval(_ start: Date, _ end: Date) -> String {
        start.formatted(.dateTime.month().day().hour().minute()) + "〜" + end.formatted(.dateTime.month().day().hour().minute()) + "未満"
    }
}
