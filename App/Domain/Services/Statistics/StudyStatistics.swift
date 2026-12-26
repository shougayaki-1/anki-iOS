import Foundation

// A ReviewLog represents one successfully persisted FSRS rating, not one unique card
// or one session. Undo deletes the log, so undone answers never enter statistics.
struct StatisticLog {
    var reviewLogID: UUID? = nil
    let cardID: UUID
    let date: Date
    let grade: ReviewGrade
    let durationMs: Int
    var beforeState: String? = nil
    var sequence = 0
    var wasNew = false
    var deckID: UUID? = nil
    var tagIDs: [UUID] = []
}

struct StatisticCardState {
    let deckID: UUID?
    let tagIDs: [UUID]
    let isSuspended: Bool
    let isNew: Bool
    let dueDate: Date
    let retrievability: Double?
}

struct StatisticsBucket: Identifiable {
    var id: Date { date }
    let date: Date
    let cards: Int
    let answers: Int
    let newAnswers: Int
    let reviewAnswers: Int
    let ratings: [ReviewGrade: Int]
    let durationMs: Int
}

typealias DailyStatistics = StatisticsBucket

private struct StatisticsAccumulator {
    var cardIDs = Set<UUID>()
    var answers = 0
    var newAnswers = 0
    var ratings: [ReviewGrade: Int] = [:]
    var durationMs = 0

    mutating func record(_ log: StatisticLog) {
        cardIDs.insert(log.cardID)
        answers += 1
        if log.wasNew { newAnswers += 1 }
        ratings[log.grade, default: 0] += 1
        durationMs += max(0, log.durationMs)
    }

    func bucket(at date: Date) -> StatisticsBucket {
        StatisticsBucket(date: date, cards: cardIDs.count, answers: answers,
                         newAnswers: newAnswers, reviewAnswers: answers - newAnswers,
                         ratings: ratings, durationMs: durationMs)
    }
}

struct StudyStatistics {
    // Compact value projections built with the existing history pass, never in body.
    var insights: [Int: [StudyInsight]] = [:]
    var comparisons: [Int: StudyVolumeComparison] = [:]
    var dashboardPeriods: [Int: StatisticsBucket] = [:] // 0 = all history
    var calendarDays: [Date: StatisticsBucket] = [:]
    var growth: [MemoryGrowthGroup] = []
    var scheduledDays: [ForecastDay] = []
    // days are newest-first to preserve the legacy summary API; trends may be
    // reversed in the chart to present time from left to right.
    var achievements: AchievementStatistics? = nil
    var memory: MemoryAnalysis? = nil
    let days: [DailyStatistics]
    let weeks: [StatisticsBucket]
    let months: [StatisticsBucket]
    let streak: Int
    let ratings: [ReviewGrade: Int]
    let durationMs: Int
    let meanRetrievability: Double?
    let overdueCount: Int
    let unattributedAnswers: Int

    static func calculate(
        logs: [StatisticLog], retrievabilities: [Double], now: Date,
        calendar: Calendar, startHour: Int,
        cards: [StatisticCardState] = [],
        selectedDeckIDs: Set<UUID>? = nil, selectedTagIDs: Set<UUID> = []
    ) -> Self {
        let studyDay = StudyDay(calendar: calendar, startHour: startHour)
        let today = studyDay.interval(containing: now).start
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: today)!.start
        let monthStart = calendar.dateInterval(of: .month, for: today)!.start

        func included(deckID: UUID?, tags: [UUID]) -> Bool {
            if let selectedDeckIDs {
                guard let deckID, selectedDeckIDs.contains(deckID) else { return false }
            }
            return selectedTagIDs.isSubset(of: Set(tags))
        }

        var daily: [Date: StatisticsAccumulator] = [:]
        var weekly: [Date: StatisticsAccumulator] = [:]
        var monthly: [Date: StatisticsAccumulator] = [:]
        var all = StatisticsAccumulator()
        var periods: [Int: StatisticsAccumulator] = [:]
        let periodStarts = [7, 30, 90].map { ($0, calendar.date(byAdding: .day, value: -($0 - 1), to: today)!) }
        var unattributedAnswers = 0
        var comparisonIDs: [Int: [Int: Set<UUID>]] = [:]
        var earliest: Date?
        let comparisonStarts = [7, 30, 90].map { ($0, calendar.date(byAdding: .day, value: -$0, to: today)!, calendar.date(byAdding: .day, value: -2 * $0, to: today)!) }

        for log in logs where log.date <= now && included(deckID: log.deckID, tags: log.tagIDs) {
            let studyDate = studyDay.interval(containing: log.date).start
            earliest = min(earliest ?? studyDate, studyDate)
            for (count, recent, previous) in comparisonStarts where studyDate >= previous && studyDate < today {
                comparisonIDs[count, default: [:]][studyDate >= recent ? 1 : 0, default: []].insert(log.cardID)
            }
            let week = calendar.dateInterval(of: .weekOfYear, for: studyDate)!.start
            let month = calendar.dateInterval(of: .month, for: studyDate)!.start
            daily[studyDate, default: StatisticsAccumulator()].record(log)
            weekly[week, default: StatisticsAccumulator()].record(log)
            monthly[month, default: StatisticsAccumulator()].record(log)
            all.record(log)
            for (count, start) in periodStarts {
                if studyDate >= start { periods[count, default: StatisticsAccumulator()].record(log) }
            }
            if log.deckID == nil { unattributedAnswers += 1 }
        }

        // Adding calendar days rather than seconds preserves the configured
        // study-day boundary across DST transitions and time-zone changes.
        let days: [StatisticsBucket] = (0..<30).map { offset in
            let date = calendar.date(byAdding: .day, value: -offset, to: now)!
            let key = studyDay.interval(containing: date).start
            return (daily[key] ?? StatisticsAccumulator()).bucket(at: key)
        }
        let weeks = (0..<12).reversed().map { offset -> StatisticsBucket in
            let key = calendar.date(byAdding: .weekOfYear, value: -offset, to: weekStart)!
            return (weekly[key] ?? StatisticsAccumulator()).bucket(at: key)
        }
        let months = (0..<12).reversed().map { offset -> StatisticsBucket in
            let key = calendar.date(byAdding: .month, value: -offset, to: monthStart)!
            return (monthly[key] ?? StatisticsAccumulator()).bucket(at: key)
        }

        var streak = 0
        var cursor = daily[today] == nil
            ? studyDay.interval(containing: calendar.date(byAdding: .day, value: -1, to: now)!).start
            : today
        while (daily[cursor]?.answers ?? 0) > 0 {
            streak += 1
            cursor = studyDay.interval(containing: calendar.date(byAdding: .day, value: -1, to: cursor)!).start
        }

        var report = Self(days: days, weeks: weeks, months: months, streak: streak,
                          ratings: all.ratings, durationMs: all.durationMs,
                          meanRetrievability: nil, overdueCount: 0,
                          unattributedAnswers: unattributedAnswers)
        report.dashboardPeriods = Dictionary(uniqueKeysWithValues: [7, 30, 90].map {
            ($0, (periods[$0] ?? StatisticsAccumulator()).bucket(at: today))
        })
        report.dashboardPeriods[0] = all.bucket(at: today)
        for (count, recent, previous) in comparisonStarts where earliest.map({ $0 <= previous }) == true {
            report.comparisons[count] = StudyVolumeComparison(days: count, previousStart: previous, recentStart: recent, end: today, previous: comparisonIDs[count]?[0]?.count ?? 0, recent: comparisonIDs[count]?[1]?.count ?? 0)
        }
        // Keep each bucket's true study-day key, including DST changes.
        report.calendarDays = Dictionary(uniqueKeysWithValues: daily.map { ($0.key, $0.value.bucket(at: $0.key)) })
        return report.updatingCurrentCards(cards, now: now, selectedDeckIDs: selectedDeckIDs,
                                           selectedTagIDs: selectedTagIDs, fallback: retrievabilities)
    }

    func updatingCurrentCards(_ cards: [StatisticCardState], now: Date,
                              selectedDeckIDs: Set<UUID>?, selectedTagIDs: Set<UUID>,
                              fallback: [Double] = []) -> Self {
        func included(deckID: UUID?, tags: [UUID]) -> Bool {
            if let selectedDeckIDs {
                guard let deckID, selectedDeckIDs.contains(deckID) else { return false }
            }
            return selectedTagIDs.isSubset(of: Set(tags))
        }
        let scopedCards = cards.filter { included(deckID: $0.deckID, tags: $0.tagIDs) && !$0.isSuspended }
        let probabilities = (cards.isEmpty ? fallback : scopedCards.compactMap(\.retrievability))
            .filter { $0.isFinite && (0...1).contains($0) }
        let mean = probabilities.isEmpty ? nil : probabilities.reduce(0, +) / Double(probabilities.count)
        let overdue = scopedCards.filter { !$0.isNew && $0.dueDate < now }.count

        var result = Self(days: days, weeks: weeks, months: months, streak: streak,
                    ratings: ratings, durationMs: durationMs,
                    meanRetrievability: mean, overdueCount: overdue,
                    unattributedAnswers: unattributedAnswers)
        result.comparisons = comparisons
        result.insights = insights
        result.dashboardPeriods = dashboardPeriods
        result.calendarDays = calendarDays
        return result
    }
}

struct WeakCardEvidence: Equatable {
    let reasons: [String]
    let score: Double
    static func evaluate(logs: [StatisticLog], difficulty: Double, retrievability: Double?, now: Date) -> Self? {
        let history = logs.filter { $0.date <= now }.sorted { $0.date < $1.date }
        guard !history.isEmpty else { return nil }
        let again = history.filter { $0.grade == .again }.count
        let ratio = Double(again) / Double(history.count)
        var reasons: [String] = []
        if history.last?.grade == .again { reasons.append("直近の評価がAgain") }
        if again >= 2 { reasons.append("期間内のAgain：\(again)回") }
        if history.count >= 3 && ratio >= 0.3 { reasons.append("Againの割合：\(Int((ratio * 100).rounded()))%（\(history.count)回答）") }
        if history.count >= 3 && difficulty >= 8 { reasons.append("FSRS難易度：\(String(format: "%.1f", difficulty))／10") }
        if history.count >= 3, let probability = retrievability, probability < 0.75 {
            reasons.append("現在の推定想起確率：\(Int((probability * 100).rounded()))%")
        }
        guard !reasons.isEmpty else { return nil }
        return Self(reasons: reasons, score: Double(again) + ratio * 3 +
            (history.last?.grade == .again ? 3 : 0) + difficulty / 10 + (1 - (retrievability ?? 1)))
    }
}

struct WeakCardItem: Identifiable {
    var id: UUID { card.cardID }
    let card: NoteItem
    let evidence: WeakCardEvidence
}

// Local practice state has no repository, scheduler, persistence or rating API.
struct WeakPracticeSession: Identifiable {
    let id = UUID()
    let cards: [NoteItem]
    private(set) var index = 0
    private(set) var revealed = false
    enum Phase { case empty, practicing, completed }
    var phase: Phase { cards.isEmpty ? .empty : (index == cards.count ? .completed : .practicing) }
    var completedCount: Int { index }
    var current: NoteItem? { cards.indices.contains(index) ? cards[index] : nil }
    mutating func restart() { index = 0; revealed = false }
    mutating func reveal() { if current != nil { revealed = true } }
    mutating func next() { guard current != nil, revealed else { return }; index += 1; revealed = false }
    mutating func previous() { guard index > 0 else { return }; index -= 1; revealed = false }
}

// Value-only analytics. No scheduler or persistence mutations.
struct MemoryCard: Identifiable {
    var state: String = "review"
    let id: UUID
    let title: String
    let stability: Double
    let difficulty: Double
    let retrievability: Double
}

struct MemoryDistribution: Identifiable {
    let id: String
    let explanation: String
    let unit: String
    let buckets: [Bucket]
    let median: Double?
    let minimum: Double?
    let maximum: Double?
    var count: Int { buckets.reduce(0) { $0 + $1.cards.count } }
    struct Bucket: Identifiable {
        var id: String { label }
        let label: String
        let cards: [MemoryCard]
    }
    static func make(id: String, explanation: String, unit: String, cards: [MemoryCard],
                     edges: [Double], labels: [String], value: (MemoryCard) -> Double) -> Self {
        let valid = cards.filter { value($0).isFinite && value($0) >= edges[0] && value($0) <= edges.last! }
        let sorted = valid.map(value).sorted()
        let middle = sorted.count / 2
        let median = sorted.isEmpty ? nil : (sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle])
        let buckets = labels.indices.map { index in
            Bucket(label: labels[index], cards: valid.filter {
                value($0) >= edges[index] && (value($0) < edges[index + 1]
                    || (index == labels.count - 1 && value($0) == edges[index + 1]))
            })
        }
        return Self(id: id, explanation: explanation, unit: unit, buckets: buckets,
                    median: median, minimum: sorted.first, maximum: sorted.last)
    }
}

struct ObservedRetention {
    let days: Int
    let start: Date
    let end: Date
    let successes: Int
    let trials: Int
    let cardIDs: [UUID]
    // Deleted or paused cards can still contribute to the observed rate. Do
    // not compare them against an unrelated active deck's current target.
    var trialsHaveCurrentTarget = true
    var rate: Double? { trials == 0 ? nil : Double(successes) / Double(trials) }
    static func calculate(logs: [StatisticLog], days: Int, now: Date,
                          calendar: Calendar, startHour: Int, targetDeckIDs: Set<UUID>? = nil) -> Self {
        let studyDay = StudyDay(calendar: calendar, startHour: startHour)
        let today = studyDay.interval(containing: now).start
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: today)!
        struct Trial: Hashable { let cardID: UUID; let day: Date }
        var seen = Set<Trial>(), successes = 0, ids = Set<UUID>()
        var covered = true
        for log in logs.filter({ $0.date >= start && $0.date <= now && $0.beforeState == "review" })
            .sorted(by: { $0.date == $1.date ? $0.sequence < $1.sequence : $0.date < $1.date }) {
            let key = Trial(cardID: log.cardID, day: studyDay.interval(containing: log.date).start)
            if seen.insert(key).inserted {
                if let targetDeckIDs, log.deckID.map(targetDeckIDs.contains) != true { covered = false }
                if log.grade != .again { successes += 1 }
                ids.insert(log.cardID)
            }
        }
        return Self(days: days, start: start, end: now, successes: successes, trials: seen.count,
                    cardIDs: ids.sorted { $0.uuidString < $1.uuidString }, trialsHaveCurrentTarget: covered)
    }
}

struct MemoryAnalysis {
    let generatedAt: Date
    let distributions: [MemoryDistribution]
    let retention: [ObservedRetention]
    let targets: [Double]
    var matureCardCount: Int {
        distributions.first!.buckets.flatMap(\.cards).filter {
            MatureCards.contains(state: $0.state, stability: $0.stability, suspended: false)
        }.count
    }
    var estimatedRemembered: Double { distributions.last!.buckets.flatMap(\.cards).reduce(0) { $0 + $1.retrievability } }
    static func calculate(cards: [MemoryCard], logs: [StatisticLog], targets: [Double],
                          now: Date, calendar: Calendar, startHour: Int, targetDeckIDs: Set<UUID>? = nil) -> Self {
        Self(generatedAt: now, distributions: [
            .make(id: "記憶の安定度（推定）", explanation: "想起確率が90%まで下がる時間尺度です。将来の保持を保証しません。", unit: "日", cards: cards,
                  edges: [0, 1, 7, 30, 90, .infinity], labels: ["0–1日", "1–7日", "7–30日", "30–90日", "90日以上"], value: { $0.stability }),
            .make(id: "覚えにくさ（推定）", explanation: "FSRSモデルの難易度は1〜10です。主観的な難しさや正答率ではありません。", unit: "／10", cards: cards,
                  edges: [1, 3, 5, 7, 9, 10], labels: ["1–3", "3–5", "5–7", "7–9", "9–10"], value: { $0.difficulty }),
            .make(id: "思い出せる可能性（推定）", explanation: "集計時点のFSRS-6想起確率です。実際に思い出せた割合とは異なります。", unit: "", cards: cards,
                  edges: [0, 0.2, 0.4, 0.6, 0.8, 1], labels: ["0–20%", "20–40%", "40–60%", "60–80%", "80–100%"], value: { $0.retrievability })
        ], retention: [7, 30, 90].map {
            .calculate(logs: logs, days: $0, now: now, calendar: calendar, startHour: startHour, targetDeckIDs: targetDeckIDs)
        },
             targets: Array(Set(targets)).sorted())
    }
}


// Shared definition for achievements and FSRS statistics; this is an estimate.
enum MatureCards {
    static let stabilityDays = 21.0
    static func contains(state: String, stability: Double, suspended: Bool) -> Bool {
        !suspended && state == "review" && stability.isFinite && stability >= stabilityDays
    }
}

enum AchievementKind: String, Codable {
    case firstStudyToday, streakAdvanced, dailyGoalReached, matureMilestone
}

struct AchievementRecord: Codable, Equatable, Identifiable {
    let id: String
    let kind: AchievementKind
    let studyDay: String
    let threshold: Int
    let value: Int
    let occurredAt: Date
    let sourceLogID: UUID
    let timeZoneID: String
    let startHour: Int
    var displayedAt: Date?
    var title: String {
        switch kind {
        case .firstStudyToday: return "今日も学習しました"
        case .streakAdvanced: return "\(value)日連続達成"
        case .dailyGoalReached: return "日次目標\(threshold)枚達成"
        case .matureMilestone: return "長期定着（推定）\(threshold)枚"
        }
    }
}

// Value API for CelebrationView. Delivery is explicitly claimed durably before display.
struct AchievementEvent: Identifiable, Equatable {
    let record: AchievementRecord
    var id: String { record.id }
    var kind: AchievementKind { record.kind }
}

struct AchievementProgress {
    static let streakMilestones = [1, 3, 7, 14, 30, 100]
    static let matureMilestones = [10, 50, 100, 500]
    let currentStreak: Int
    let longestStreak: Int
    let studiedToday: Bool
    let uniqueCardsToday: Int

    static func dayKey(_ date: Date, calendar: Calendar, startHour: Int) -> String {
        let start = StudyDay(calendar: calendar, startHour: startHour).interval(containing: date).start
        let parts = calendar.dateComponents([.year, .month, .day], from: start)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    static func calculate(logs: [(cardID: UUID, date: Date)], now: Date,
                          calendar: Calendar, startHour: Int) -> Self {
        let day = StudyDay(calendar: calendar, startHour: startHour)
        let today = day.interval(containing: now).start
        var days: [Date: Set<UUID>] = [:]
        for log in logs where log.date <= now {
            days[day.interval(containing: log.date).start, default: []].insert(log.cardID)
        }
        func previous(_ date: Date) -> Date {
            day.interval(containing: calendar.date(byAdding: .day, value: -1, to: date)!).start
        }
        var cursor = days[today] == nil ? previous(today) : today
        var current = 0
        while days[cursor] != nil { current += 1; cursor = previous(cursor) }
        var longest = 0, run = 0, last: Date?
        for date in days.keys.sorted() {
            run = last == previous(date) ? run + 1 : 1
            longest = max(longest, run); last = date
        }
        return Self(currentStreak: current, longestStreak: longest, studiedToday: days[today] != nil,
                    uniqueCardsToday: days[today]?.count ?? 0)
    }
}


extension Notification.Name {
    static let studyAchievementEventsAvailable = Notification.Name("studyAchievementEventsAvailable")
}


// UI-only projection. Managed SwiftData models never enter this value API.
struct AchievementStatistics {
    let progress: AchievementProgress
    let history: [AchievementRecord]

    private struct Boundary: Hashable {
        let timeZoneID: String
        let startHour: Int
    }

    // One grouping per study-day definition, shared by all events using it.
    // First timestamps per card let us verify historical goals without counting
    // answers that were saved later on that same day.
    private struct DayIndex {
        let calendar: Calendar
        let startHour: Int
        let firstDates: [Date: [Date]]
        let streaks: [Date: Int]

        init(logs: [StatisticLog], calendar: Calendar, startHour: Int) throws {
            self.calendar = calendar; self.startHour = startHour
            let day = StudyDay(calendar: calendar, startHour: startHour)
            var firstByCard: [Date: [UUID: Date]] = [:]
            for log in logs {
                try Task.checkCancellation()
                let key = day.interval(containing: log.date).start
                let previous = firstByCard[key]?[log.cardID] ?? log.date
                firstByCard[key, default: [:]][log.cardID] = min(previous, log.date)
            }
            firstDates = firstByCard.mapValues { $0.values.sorted() }
            var lengths: [Date: Int] = [:]
            for key in firstByCard.keys.sorted() {
                try Task.checkCancellation()
                let previous = day.interval(containing: calendar.date(byAdding: .day, value: -1, to: key)!).start
                lengths[key] = (lengths[previous] ?? 0) + 1
            }
            streaks = lengths
        }

        func progress(at now: Date) -> AchievementProgress {
            let day = StudyDay(calendar: calendar, startHour: startHour)
            let today = day.interval(containing: now).start
            let dates = firstDates[today] ?? []
            // Upper bound: number of unique cards first evaluated at or before now.
            var lower = 0, upper = dates.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if dates[middle] <= now { lower = middle + 1 } else { upper = middle }
            }
            let studied = lower > 0
            let previous = day.interval(containing: calendar.date(byAdding: .day, value: -1, to: today)!).start
            let longest = firstDates.reduce(0) { result, entry in
                entry.value.first.map { $0 <= now } == true ? max(result, streaks[entry.key] ?? 0) : result
            }
            return AchievementProgress(currentStreak: streaks[studied ? today : previous] ?? 0,
                longestStreak: longest, studiedToday: studied, uniqueCardsToday: lower)
        }

        func validates(_ record: AchievementRecord) -> Bool {
            let day = StudyDay(calendar: calendar, startHour: startHour).interval(containing: record.occurredAt).start
            let dates = firstDates[day] ?? []
            guard dates.first.map({ $0 <= record.occurredAt }) == true else { return false }
            switch record.kind {
            case .firstStudyToday: return true
            case .streakAdvanced: return (streaks[day] ?? 0) >= record.value
            case .dailyGoalReached:
                // The sorted first timestamps contain one entry per Card UUID.
                return record.threshold <= 0 || (dates.count >= record.threshold && dates[record.threshold - 1] <= record.occurredAt)
            case .matureMilestone: return false
            }
        }
    }

    static func calculate(logs: [StatisticLog], records: [AchievementRecord], matureCount: Int,
                          now: Date, calendar: Calendar, startHour: Int) throws -> Self {
        let currentBoundary = Boundary(timeZoneID: calendar.timeZone.identifier, startHour: startHour)
        let current = try DayIndex(logs: logs, calendar: calendar, startHour: startHour)
        var indexes = [currentBoundary: current]
        let ids = Set(logs.compactMap(\.reviewLogID))
        var history: [AchievementRecord] = []
        for record in records {
            try Task.checkCancellation()
            if record.displayedAt != nil { history.append(record); continue }
            guard ids.contains(record.sourceLogID) else { continue }
            if record.kind == .matureMilestone {
                if matureCount >= record.threshold { history.append(record) }
                continue
            }
            var eventCalendar = calendar
            eventCalendar.timeZone = TimeZone(identifier: record.timeZoneID) ?? calendar.timeZone
            let boundary = Boundary(timeZoneID: eventCalendar.timeZone.identifier, startHour: record.startHour)
            if indexes[boundary] == nil {
                indexes[boundary] = try DayIndex(logs: logs, calendar: eventCalendar, startHour: record.startHour)
            }
            if indexes[boundary]!.validates(record) { history.append(record) }
        }
        return Self(progress: current.progress(at: now), history: history.sorted { $0.occurredAt > $1.occurredAt })
    }
}

struct GardenGrowth {
    let logID: UUID
    let cardID: UUID
    let from: GardenStage
    let to: GardenStage
    let payload: Data
}

// Presentation classification shares MatureCards; no time-dependent FSRS estimates.
enum GardenStage: Int, CaseIterable, Identifiable {
    case seed, sprout, plant, flower
    var id: Int { rawValue }
    var title: String { ["種", "芽", "若い植物", "花"][rawValue] }
    var definition: String {
        ["未学習 · New", "学習中・再学習中", "Review · Stability 21日未満", "長期定着 · Review · Stability 21日以上"][rawValue]
    }
    static func classify(state: String, stability: Double) -> Self {
        if state == "new" { return .seed }
        if state == "learning" || state == "relearning" { return .sprout }
        return MatureCards.contains(state: state, stability: stability, suspended: false) ? .flower : .plant
    }
}

// Exhaustive, disjoint current-card categories; maturation has one shared owner.
struct MemoryGrowthGroup: Identifiable {
    let stage: GardenStage
    var id: String { stage.title }
    var explanation: String { stage.definition }
    let cards: [MemoryCard]

    static func garden(cards: [MemoryCard]) -> [Self] {
        let grouped = Dictionary(grouping: cards) { GardenStage.classify(state: $0.state, stability: $0.stability) }
        return GardenStage.allCases.map { stage in
            Self(stage: stage, cards: grouped[stage] ?? [])
        }
    }
}


// Evidence is a value snapshot from StatisticsReader, never a persistence command.
struct StudyVolumeComparison {
    let days: Int
    let previousStart: Date
    let recentStart: Date
    let end: Date
    let previous: Int
    let recent: Int
}

struct StudyInsight: Identifiable {
    enum Rule: String { case volume, forecastPeak, retention, streak }
    enum Evidence {
        case volume(StudyVolumeComparison)
        case forecast(days: [ForecastDay], peak: Date)
        case retention(ObservedRetention, target: Double)
        case streak(days: Int, todayCards: Int, date: Date)
    }
    let rule: Rule
    let title: String
    let explanation: String
    let start: Date
    let end: Date
    let evidence: Evidence
    var id: String { rule.rawValue }
    // The dashboard shows only the first result. Detail keeps every supported
    // explanation. These cutoffs rank observations; they do not affect study.
    private enum Priority: Int {
        case milestone, concentratedForecast, retentionGap, growth, forecast, retention
    }

    private var priority: Priority {
        switch evidence {
        case .streak: return .milestone
        case .volume: return .growth
        case .forecast(let days, let peak):
            let count = days.first { $0.start == peak }?.scheduled ?? 0
            let total = days.reduce(0) { $0 + $1.scheduled }
            return count >= 7 && count * 2 >= total ? .concentratedForecast : .forecast
        case .retention(let observed, let target):
            // Compare the whole percentages shown in the headline.
            guard let rate = observed.rate else { return .retention }
            return abs((rate * 100).rounded() - (target * 100).rounded()) >= 10 ? .retentionGap : .retention
        }
    }

    var global: Bool { rule == .streak }
    var icon: String {
        switch rule { case .volume: return "chart.bar"; case .forecastPeak: return "calendar"; case .retention: return "brain.head.profile"; case .streak: return "flame" }
    }

    static func generate(stats: StudyStatistics, days: Int, now: Date, calendar: Calendar, startHour: Int,
                         includeGlobal: Bool = true) -> [Self] {
        var candidates: [Self] = []
        if days > 0, let comparison = stats.comparisons[days], comparison.recent > comparison.previous {
            candidates.append(Self(rule: .volume, title: "前の\(days)日間より\(comparison.recent - comparison.previous)枚多く学習",
                explanation: "昨日までの\(days)日間とその前の\(days)日間で、異なるカードの枚数を比較しました。",
                start: comparison.previousStart, end: comparison.end, evidence: .volume(comparison)))
        }

        let scheduled = Array(stats.scheduledDays.prefix(7))
        let total = scheduled.reduce(0) { $0 + $1.scheduled }
        // A peak needs at least two cards and twice the seven-day average.
        // For equal maxima the earliest date owns the headline and the chart.
        if scheduled.count == 7, let first = scheduled.first, let last = scheduled.last,
           let peak = scheduled.min(by: { $0.scheduled == $1.scheduled ? $0.start < $1.start : $0.scheduled > $1.scheduled }),
           peak.scheduled >= 2, peak.scheduled * 7 >= 2 * total {
            candidates.append(Self(rule: .forecastPeak, title: "\(peak.start.formatted(.dateTime.month().day()))は復習予定\(peak.scheduled)枚",
                explanation: "今日から7日間に予定された\(total)枚のうち、最も多い日です。",
                start: first.start, end: last.end, evidence: .forecast(days: scheduled, peak: peak.start)))
        }

        if days > 0, let memory = stats.memory, memory.targets.count == 1,
           let target = memory.targets.first, (0...1).contains(target),
           let retention = memory.retention.first(where: { $0.days == days }),
           retention.trials >= 20, retention.trialsHaveCurrentTarget, let rate = retention.rate {
            candidates.append(Self(rule: .retention, title: "実測保持率\(Int((rate * 100).rounded()))%・目標\(Int((target * 100).rounded()))%",
                explanation: "今日を含む\(days)日間で、対象の\(retention.trials)回中\(retention.successes)回がHard以上でした。",
                start: retention.start, end: retention.end, evidence: .retention(retention, target: target)))
        }

        if includeGlobal, let progress = stats.achievements?.progress, progress.studiedToday,
           progress.currentStreak > 1, AchievementProgress.streakMilestones.contains(progress.currentStreak) {
            let today = StudyDay(calendar: calendar, startHour: startHour).interval(containing: now).start
            candidates.append(Self(rule: .streak, title: "\(progress.currentStreak)日連続で学習しました",
                explanation: "今日の学習は\(progress.uniqueCardsToday)枚。全デッキ共通の実績です。",
                start: calendar.date(byAdding: .day, value: 1 - progress.currentStreak, to: today)!, end: now,
                evidence: .streak(days: progress.currentStreak, todayCards: progress.uniqueCardsToday, date: today)))
        }
        // At most one candidate per rule, with a stable tie breaker if ranks converge.
        return candidates.sorted { $0.priority == $1.priority ? $0.id < $1.id : $0.priority.rawValue < $1.priority.rawValue }
    }
}
