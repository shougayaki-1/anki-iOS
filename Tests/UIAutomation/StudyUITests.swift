import XCTest
import UIKit

final class StudyUITests: XCTestCase {
    private func showStudyMethods(_ app: XCUIApplication) {
        if app.buttons["openSessionAnswerLimit"].exists { return }
        let methods = app.descendants(matching: .any)["学習方法を変更"].firstMatch
        XCTAssertTrue(methods.waitForExistence(timeout: 15))
        scrollTo(methods, app: app)
        methods.tap()
        XCTAssertTrue(app.buttons["openSessionAnswerLimit"].waitForExistence(timeout: 5))
    }

    func testLiveActivityRepresentativeSessionResumeAndSetting() {
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-recommendation", "five", "-study-test-reduce-motion"]
        app.launch()
        XCTAssertTrue(app.buttons["startRecommended"].waitForExistence(timeout: 15))
        app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        app.buttons["revealAnswer"].tap(); app.buttons["grade-1"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["sessionProgress"].label, "今回 1 / 5枚")
        attach(app, "Issue233-session-progress")
        app.buttons["pauseStudy"].tap()
        XCTAssertTrue(app.buttons["resumeStudy"].waitForExistence(timeout: 10))
        app.buttons["resumeStudy"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["sessionProgress"].label, "今回 1 / 5枚")
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(springboard.wait(for: .runningForeground, timeout: 10))
        let screen = XCTAttachment(screenshot: springboard.screenshot())
        screen.name = "Issue233-background-island"; screen.lifetime = .keepAlways; add(screen)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["resumeStudy"].waitForExistence(timeout: 15))
        app.buttons["resumeStudy"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["sessionProgress"].label, "今回 1 / 5枚")
        app.buttons["pauseStudy"].tap()
        app.tabBars.buttons["設定"].tap()
        app.buttons["settingsNotifications"].tap()
        let toggle = app.switches["liveActivityEnabled"]
        if !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        if toggle.value as? String == "1" {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        XCTAssertEqual(toggle.value as? String, "0")
        attach(app, "Issue233-setting-off")
        app.tabBars.buttons["ホーム"].tap()
        app.buttons["resumeStudy"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        app.buttons["revealAnswer"].tap(); app.buttons["grade-1"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["sessionProgress"].label, "今回 2 / 5枚")
        app.terminate()
    }

    func testRecommendedStudyContinuesInPlaceOrEndsWhenNoEligibleCards() {
        for (scenario, count) in [("continue", 5), ("overCap", 2), ("zeroLimit", 1), ("wait", 1)] {
            let app = XCUIApplication()
            app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-recommendation", scenario, "-study-test-reduce-motion"]
            if scenario == "overCap" { app.launchArguments.append("-study-test-dark") }
            app.launch()
            let start = app.buttons["startRecommended"]
            XCTAssertTrue(start.waitForExistence(timeout: 15))
            XCTAssertTrue(start.label.contains("まず復習\(count)枚"))
            if scenario == "continue" { attach(app, "Issue250-home") }
            start.tap()
            for _ in 0..<count {
                XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
                app.buttons["revealAnswer"].tap()
                app.buttons[scenario == "wait" ? "grade-1" : "grade-4"].tap()
            }
            XCTAssertTrue(app.staticTexts["reviewEmptyTitle"].waitForExistence(timeout: 10))
            XCTAssertEqual(app.staticTexts["sessionProgress"].label, "今回 \(count) / \(count)枚")
            XCTAssertTrue(app.buttons["undoReview"].isEnabled)
            let next = app.buttons["startAnotherSession"]
            let finish = app.buttons["finishReview"]
            XCTAssertTrue(finish.isHittable)
            if scenario == "continue" || scenario == "overCap" {
                XCTAssertTrue(next.isHittable)
                XCTAssertGreaterThanOrEqual(next.frame.height, 56)
                XCTAssertEqual(next.label, scenario == "continue" ? "続ける（新規3枚）" : "続ける（復習1枚）")
                attach(app, "Issue251-" + scenario)
                if scenario == "continue" {
                    app.buttons["pauseStudy"].tap()
                    XCTAssertTrue(app.buttons["completeStudy"].waitForExistence(timeout: 10))
                    app.terminate(); app.launch()
                    app.buttons["completeStudy"].tap()
                    XCTAssertTrue(next.waitForExistence(timeout: 10))
                    XCTAssertTrue(app.buttons["undoReview"].isEnabled)
                }
                next.tap()
                XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
                XCTAssertFalse(app.buttons["undoReview"].isEnabled)
                XCTAssertEqual(app.staticTexts["sessionProgress"].label, scenario == "continue" ? "0回答 / 上限20回答" : "今回 0 / 1枚")
                XCTAssertTrue(app.staticTexts["reviewQuestion"].label.contains(scenario == "continue" ? "次の新規" : "今日の復習"))
            } else {
                XCTAssertFalse(next.exists)
                XCTAssertGreaterThanOrEqual(finish.frame.height, 56)
                if scenario == "wait" { XCTAssertTrue(app.staticTexts["reviewNextShortDue"].exists) }
                else { XCTAssertTrue(app.buttons["reviewChangeNewLimit"].exists) }
            }
            app.terminate()
        }
    }

    func testFiveCardReviewFinishesWithFixedProgressForBothStartActions() {
        for action in ["start-review", "startRecommended"] {
            let app = XCUIApplication()
            app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-recommendation", "five", "-study-test-reduce-motion"]
            app.launch()
            if action == "start-review" { showStudyMethods(app) }
            XCTAssertTrue(app.buttons[action].waitForExistence(timeout: 15))
            app.buttons[action].tap()
            var questions = Set<String>()
            for index in 0..<5 {
                XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
                XCTAssertEqual(app.staticTexts["sessionProgress"].label, "今回 \(index) / 5枚")
                questions.insert(app.staticTexts["reviewQuestion"].label)
                app.buttons["revealAnswer"].tap()
                app.buttons["grade-1"].tap()
            }
            XCTAssertEqual(questions.count, 5)
            XCTAssertTrue(app.staticTexts["reviewEmptyTitle"].waitForExistence(timeout: 10))
            XCTAssertEqual(app.staticTexts["reviewEmptyTitle"].label, "今回の5枚を完了しました")
            XCTAssertEqual(app.staticTexts["sessionProgress"].label, "今回 5 / 5枚")
            app.buttons["undoReview"].tap()
            XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
            XCTAssertEqual(app.staticTexts["sessionProgress"].label, "今回 4 / 5枚")
            app.terminate()
        }
    }

    func testCelebrationAfterRealSessionUndoPauseAndRestart() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-celebration-flow", "-study-test-reduce-motion"]
        app.launch()
        XCTAssertTrue(app.buttons["startRecommended"].waitForExistence(timeout: 15))
        app.buttons["startRecommended"].tap()
        for _ in 0..<3 {
            XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
            app.buttons["revealAnswer"].tap(); app.buttons["grade-4"].tap()
        }
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["closeCelebration"].exists)
        app.buttons["pauseStudy"].tap()
        XCTAssertTrue(app.buttons["showPendingCelebration"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["closeCelebration"].exists)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["resumeStudy"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["closeCelebration"].exists)
        app.buttons["resumeStudy"].tap()
        XCTAssertTrue(app.buttons["undoReview"].waitForExistence(timeout: 10))
        app.buttons["undoReview"].tap()
        for _ in 0..<2 {
            XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
            app.buttons["revealAnswer"].tap(); app.buttons["grade-4"].tap()
        }
        XCTAssertTrue(app.buttons["finishReview"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["undoReview"].isEnabled)
        XCTAssertFalse(app.buttons["closeCelebration"].exists)
        app.buttons["finishReview"].tap()
        XCTAssertTrue(app.buttons["closeCelebration"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home); app.activate()
        XCTAssertTrue(app.buttons["closeCelebration"].waitForExistence(timeout: 10))
        app.buttons["celebrationRecords"].tap()
        XCTAssertTrue(app.navigationBars["達成履歴"].waitForExistence(timeout: 10))
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["ホーム"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["closeCelebration"].exists)
        XCTAssertFalse(app.buttons["showPendingCelebration"].exists)
    }

    func testCelebrationScreensAndDismissalToRecords() {
        for scenario in ["first", "normal", "milestone", "goal", "mature", "multiple"] {
            let app = XCUIApplication()
            app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-celebration", scenario]
            if scenario == "first" { app.launchArguments += ["-study-test-reduce-motion"] }
            if scenario == "mature" { app.launchArguments += ["-study-test-dark"] }
            app.launch()
            XCTAssertTrue(app.buttons["closeCelebration"].waitForExistence(timeout: 15))
            XCTAssertTrue(app.buttons["celebrationPrimary"].isHittable)
            XCTAssertGreaterThanOrEqual(app.buttons["celebrationPrimary"].frame.width, app.frame.width * 0.7)
            XCTAssertGreaterThanOrEqual(app.buttons["celebrationPrimary"].frame.height, 56)
            XCTAssertEqual(app.buttons["celebrationPrimary"].label, "ホームへ")
            Thread.sleep(forTimeInterval: 1.7)
            attach(app, "Issue103-" + scenario)
            if scenario == "multiple" {
                app.buttons["celebrationRecords"].tap()
                XCTAssertTrue(app.navigationBars["達成履歴"].waitForExistence(timeout: 10))
            } else {
                app.buttons["closeCelebration"].tap()
                XCTAssertTrue(app.tabBars.buttons["ホーム"].waitForExistence(timeout: 10))
            }
            app.terminate()
        }
    }

    func testReviewHomeSeparatesAnswerLimitAndCardPoolAndStartsInOneTap() {
        for scenario in ["few", "many", "empty", "resume"] {
            let app = XCUIApplication()
            app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-recommendation", scenario, "-study-test-reduce-motion"]
            if scenario == "many" { app.launchArguments += ["-study-test-dark"] }
            app.launch()
            let recommendation = app.buttons["startRecommended"]
            if scenario == "empty" {
                XCTAssertTrue(app.staticTexts["今は学習できるカードがありません"].waitForExistence(timeout: 15))
                XCTAssertFalse(recommendation.exists)
                XCTAssertFalse(app.buttons["start-review"].exists)
            } else if scenario == "resume" {
                XCTAssertTrue(app.buttons["resumeStudy"].waitForExistence(timeout: 15))
                XCTAssertFalse(recommendation.exists)
            } else {
                XCTAssertTrue(recommendation.waitForExistence(timeout: 15))
                XCTAssertTrue(recommendation.isHittable)
                XCTAssertTrue(recommendation.label.contains("最大20回答"))
                XCTAssertTrue(recommendation.label.contains(scenario == "many" ? "復習待ち：200枚" : "復習待ち：1枚"))
                XCTAssertTrue(recommendation.label.contains(scenario == "many" ? "約8分" : "約1分"))
                XCTAssertLessThan(recommendation.frame.maxY, app.tabBars.firstMatch.frame.minY)
                XCTAssertLessThan(app.staticTexts["今日の学習（全デッキ）"].frame.minY, recommendation.frame.minY)
                XCTAssertTrue(recommendation.label.hasPrefix("学習を始める"))
                XCTAssertTrue(recommendation.label.contains(scenario == "many" ? "まず復習20枚" : "まず復習1枚"))
                XCTAssertGreaterThanOrEqual(recommendation.frame.height, 56)
                XCTAssertFalse(app.buttons["start-mixed"].exists)
                XCTAssertFalse(app.buttons["openSessionAnswerLimit"].exists)
                app.descendants(matching: .any)["おすすめの詳細"].firstMatch.tap()
                XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "忘れそうなカードから")).count, scenario == "many" ? 1 : 0)
            }
            attach(app, "Issue187-" + scenario)
            if scenario == "few" || scenario == "many" {
                recommendation.tap()
                XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
            }
            app.terminate()
        }
    }

    func testHomeAnswerLimitChangesLabelsAndKeepsResumeIndependent() {
        let app = app()
        create(app, question: "Home limit question", answer: "Answer")
        app.tabBars.buttons["ホーム"].tap()
        let start = app.buttons["startRecommended"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertTrue(start.label.contains("最大20回答"))
        XCTAssertTrue(start.label.contains("新規カード：1枚"))
        for limit in [10, 0, 20] {
            showStudyMethods(app)
            scrollTo(app.buttons["openSessionAnswerLimit"], app: app)
            app.buttons["openSessionAnswerLimit"].tap()
            let choice = app.buttons[limit == 0 ? "回答上限なし" : "最大\(limit)回答"]
            scrollTo(choice, app: app); choice.tap()
            app.buttons["閉じる"].tap()
            XCTAssertTrue(start.label.contains(limit == 0 ? "上限なし" : "最大\(limit)回答"))
            XCTAssertTrue(start.label.contains("1枚"))
            let mixed = app.buttons["start-mixed"]
            scrollTo(mixed, app: app)
            XCTAssertTrue(mixed.label.contains(limit == 0 ? "上限なし" : "最大\(limit)回答"))
            XCTAssertTrue(mixed.label.contains("1枚"))
            for _ in 0..<3 { app.swipeDown() }
        }
        scrollTo(start, app: app); start.tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        let remainingBeforePause = app.staticTexts["remainingQuestions"].label
        app.buttons["pauseStudy"].tap()
        showStudyMethods(app)
        scrollTo(app.buttons["openSessionAnswerLimit"], app: app)
        app.buttons["openSessionAnswerLimit"].tap()
        app.buttons["最大10回答"].tap(); app.buttons["閉じる"].tap()
        XCTAssertEqual(app.buttons["resumeStudy"].label, "続きから")
        scrollTo(app.buttons["resumeStudy"], app: app)
        app.buttons["resumeStudy"].tap()
        XCTAssertTrue(app.staticTexts["remainingQuestions"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["remainingQuestions"].label, remainingBeforePause)
        attach(app, "Issue88-resume-keeps-original-limit")
    }
    #if targetEnvironment(macCatalyst)
    func testMacKeyboardEditStudyAndSharedWindows() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-numeric-mask"]
        app.launch()
        let library = app.buttons["sidebarTab-1"]
        XCTAssertTrue(library.waitForExistence(timeout: 20))
        app.typeKey("2", modifierFlags: .command)
        let note = app.staticTexts["Numeric mask fixture"]
        XCTAssertTrue(note.waitForExistence(timeout: 10)); note.tap()
        app.buttons["editNote"].tap()
        let question = app.descendants(matching: .any)["questionInput"]
        XCTAssertTrue(question.waitForExistence(timeout: 10)); question.tap(); question.typeText(" Mac edited")
        app.typeKey("s", modifierFlags: .command)
        XCTAssertTrue(app.buttons["editNote"].waitForExistence(timeout: 10))
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.buttons["startRecommended"].waitForExistence(timeout: 10)); app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["reviewQuestion"].label.contains("Mac edited"))
        app.typeKey(XCUIKeyboardKey.return, modifierFlags: .command)
        XCTAssertTrue(app.buttons["grade-4"].waitForExistence(timeout: 10))
        app.typeKey("4", modifierFlags: .command)
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        app.buttons["pauseStudy"].tap()
        let windows = app.windows.count
        app.typeKey("n", modifierFlags: [.command, .shift])
        let extra = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.windows.count > windows }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [extra], timeout: 10), .completed)
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "Issue20-Mac-windows"
        screenshot.lifetime = .keepAlways; add(screenshot)
    }
    #endif

    private func iPadFourFormatsInPortraitAndLandscape() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad simulator acceptance") }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-hints"]
        app.launch()
        XCTAssertTrue(app.buttons["startRecommended"].waitForExistence(timeout: 20)); app.buttons["startRecommended"].tap()
        var seen = Set<String>()
        for index in 0..<7 {
            XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
            seen.insert(app.staticTexts["reviewQuestion"].label)
            XCUIDevice.shared.orientation = index.isMultiple(of: 2) ? .portrait : .landscapeLeft
            app.buttons["revealAnswer"].tap()
            XCTAssertTrue(app.buttons["grade-4"].isHittable); app.buttons["grade-4"].tap()
        }
        XCTAssertGreaterThanOrEqual(seen.count, 4)
        XCTAssertTrue(app.buttons["finishReview"].waitForExistence(timeout: 10))
        app.buttons["finishReview"].tap()
    }

    func testIPadHierarchyFilterAndAccessibleSidebar() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad simulator acceptance") }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-home-filters"]
        app.launch()
        XCTAssertTrue(app.buttons["sidebarTab-1"].waitForExistence(timeout: 20))
        let expand = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "の子デッキを開閉")).firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 5)); expand.tap()
        let child = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label ENDSWITH %@", "sidebarDeck-", "Child")).firstMatch
        XCTAssertTrue(child.waitForExistence(timeout: 5)); child.tap()
        XCTAssertTrue(app.staticTexts["Both tags"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Other card"].exists)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        app.buttons["sidebarTab-1"].tap()
        XCTAssertTrue(app.staticTexts["Other card"].waitForExistence(timeout: 5))
        app.terminate()
        try iPadFourFormatsInPortraitAndLandscape()
    }

    func testIPadSidebarRotationEditAndStudy() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad simulator acceptance") }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-numeric-mask"]
        app.launch()
        let library = app.buttons["sidebarTab-1"]
        XCTAssertTrue(library.waitForExistence(timeout: 20)); library.tap()
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        app.buttons["libraryActions"].tap()
        XCTAssertTrue(app.buttons["openOCR"].exists)
        XCTAssertTrue(app.buttons["openImport"].exists)
        app.buttons["sidebarTab-1"].tap()
        app.staticTexts["Numeric mask fixture"].tap()
        app.buttons["editNote"].tap()
        let question = app.descendants(matching: .any)["questionInput"]
        XCTAssertTrue(question.waitForExistence(timeout: 10))
        question.tap(); question.typeText(" iPad edited")
        app.buttons["saveNote"].tap()
        XCTAssertTrue(app.buttons["editNote"].waitForExistence(timeout: 10))
        // Rotate while a pushed detail is present; the shared store must survive.
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.orientation = .landscapeLeft
        let home = app.buttons["sidebarTab-0"]
        XCTAssertTrue(home.waitForExistence(timeout: 10)); home.tap()
        app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 10))
        let text = app.staticTexts["reviewQuestion"]
        XCTAssertTrue(text.label.contains("iPad edited"))
        XCTAssertLessThanOrEqual(text.frame.width, 760)
        app.buttons["revealAnswer"].tap(); app.buttons["grade-4"].tap()
        app.buttons["undoReview"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].exists)
        app.buttons["pauseStudy"].tap()
        app.buttons["sidebarTab-2"].tap()
        XCTAssertTrue(app.staticTexts["todayAnswerCount"].waitForExistence(timeout: 10))
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = "Issue19-iPad-sidebar"
        image.lifetime = .keepAlways; add(image)
    }

    override func setUp() {
        super.setUp()
        addUIInterruptionMonitor(withDescription: "Dismiss incidental dictation setup") { alert in
            for label in ["今はしない", "Not Now"] where alert.buttons[label].exists {
                alert.buttons[label].tap(); return true
            }
            return false
        }
    }
    func app() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString]
        app.launch()
        return app
    }
    func testVerticalRubyPreviewLearningUndoAndRelaunch() {
        richTextScenario(question: "｜春暁《しゅんぎょう》12年。\n｜東京《とうきょう》", prefix: "Issue51-vertical-ruby")
    }
    func testKanbunPreviewLearningUndoAndRelaunch() {
        richTextScenario(question: "不［＃（ズ）］［＃レ］知［＃（ラ）］。\n｜未《いま》［＃「未」の左に「ザル」のルビ］［＃（ダ）］［＃レ］若［＃（カ）］［＃二］知［＃（シクシテ）］［＃一レ］。", prefix: "Issue52-kanbun")
    }
    private func richTextScenario(question source: String, prefix: String) {
        let app = app()
        app.tabBars.buttons["ライブラリ"].tap(); app.buttons["addNote"].tap()
        let layout = app.buttons["questionLayout"]
        scrollTo(layout, app: app); layout.tap(); app.buttons["縦書き"].tap()
        let question = app.descendants(matching: .any)["questionInput"]
        scrollTo(question, app: app); question.tap(); question.typeText(source)
        let answer = app.descendants(matching: .any)["answerInput"]
        scrollTo(answer, app: app); answer.tap(); answer.typeText("Answer remains hidden")
        let preview = app.buttons["previewNote"]
        scrollTo(preview, app: app); preview.tap()
        XCTAssertTrue(app.descendants(matching: .any)["previewQuestion"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["previewAnswer"].exists)
        attach(app, prefix + "-preview")
        app.buttons["previewReveal"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["previewAnswer"].exists)
        app.buttons["closePreview"].tap(); app.buttons["saveNote"].tap()
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["reviewQuestion"].waitForExistence(timeout: 10))
        attach(app, prefix + "-review")
        app.buttons["revealAnswer"].tap(); app.buttons["grade-3"].tap()
        app.buttons["undoReview"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["reviewQuestion"].exists)
        app.terminate(); app.launch()
        app.buttons["resumeStudy"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["reviewQuestion"].waitForExistence(timeout: 10))
    }

    func testWeakPracticeRevealFinishLeavesNormalSessionAvailable() {
        let app = app()
        create(app, question: "Weak practice question", answer: "Weak practice answer")
        app.tabBars.buttons["ホーム"].tap()
        app.buttons["startRecommended"].tap()
        app.buttons["revealAnswer"].tap()
        app.buttons["grade-1"].tap()
        app.buttons["pauseStudy"].tap()
        app.tabBars.buttons["ライブラリ"].tap()
        app.buttons["openWeakCards"].tap()
        XCTAssertTrue(app.staticTexts["直近の評価がAgain"].waitForExistence(timeout: 5))
        app.buttons["startWeakPractice"].tap()
        XCTAssertTrue(app.staticTexts["weakPracticeQuestion"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["weakPracticeAnswer"].exists)
        app.buttons["revealWeakPractice"].tap()
        XCTAssertEqual(app.staticTexts["weakPracticeAnswer"].label, "Weak practice answer")
        app.buttons["nextWeakPractice"].tap()
        XCTAssertTrue(app.staticTexts["weakPracticeCompleted"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["weakPracticeCompletedCount"].label, "練習したカード：1枚")
        app.buttons["restartWeakPractice"].tap()
        XCTAssertTrue(app.staticTexts["weakPracticeQuestion"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["weakPracticeAnswer"].exists)
        XCTAssertFalse(app.staticTexts["weakPracticeCompleted"].exists)
        app.buttons["revealWeakPractice"].tap()
        app.buttons["nextWeakPractice"].tap()
        app.buttons["finishWeakPractice"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["ホーム"].tap()
        XCTAssertTrue(app.buttons["resumeStudy"].exists || app.staticTexts["nextShortReview"].exists)
    }

    func testDeckLearningOverrideSavesAndSurvivesRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-daily-widget"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["ライブラリ"].waitForExistence(timeout: 15))
        app.tabBars.buttons["ライブラリ"].tap()
        scrollTo(app.buttons["マイデッキの操作"], app: app)
        app.buttons["マイデッキの操作"].tap(); app.buttons["デッキを編集"].tap()
        let limit = app.switches["新規上限を指定"]
        scrollTo(limit, app: app); limit.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(limit.value as? String, "1")
        editNumber(app, id: "deckNewLimit", text: "501")
        XCTAssertTrue(app.staticTexts["deckNewLimitError"].exists)
        XCTAssertFalse(app.buttons["保存"].isEnabled)
        app.buttons["deckNewLimitClear"].tap()
        app.buttons["deckNewLimitDone"].tap()
        XCTAssertTrue(app.staticTexts["deckNewLimitError"].exists)
        app.buttons["deckNewLimitCancel"].tap()
        XCTAssertTrue(app.buttons["保存"].isEnabled)
        for value in ["0", "500", "200"] {
            editNumber(app, id: "deckNewLimit", text: value)
            XCTAssertTrue((app.textFields["deckNewLimit"].value as? String)?.contains(value) == true)
        }
        let retention = app.switches["目標保持率を指定"]
        scrollTo(retention, app: app); retention.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(retention.value as? String, "1")
        for value in ["80", "90", "97"] { editNumber(app, id: "deckRetention", text: value) }
        app.buttons["保存"].tap()
        XCTAssertTrue(app.buttons["マイデッキの操作"].waitForExistence(timeout: 5))
        app.launchArguments.removeAll { $0 == "-study-test-daily-widget" }
        app.terminate(); app.launch()
        app.tabBars.buttons["ライブラリ"].tap()
        scrollTo(app.buttons["マイデッキの操作"], app: app)
        app.buttons["マイデッキの操作"].tap(); app.buttons["デッキを編集"].tap()
        XCTAssertEqual(app.switches["新規上限を指定"].value as? String, "1")
        XCTAssertEqual(app.switches["目標保持率を指定"].value as? String, "1")
        XCTAssertTrue((app.textFields["deckNewLimit"].value as? String)?.contains("200") == true)
        XCTAssertTrue((app.textFields["deckRetention"].value as? String)?.contains("97") == true)
        for toggle in [limit, retention] {
            scrollTo(toggle, app: app)
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            XCTAssertEqual(toggle.value as? String, "0")
        }
        app.buttons["cancelDeckEditor"].tap()
        app.buttons["マイデッキの操作"].tap(); app.buttons["デッキを編集"].tap()
        XCTAssertEqual(limit.value as? String, "1")
        XCTAssertEqual(retention.value as? String, "1")
    }

    func testHomeResponseSettingPersistsAndStartsTyping() {
        let app = app()
        create(app, question: "Mode snapshot", answer: "Tokyo")
        app.tabBars.buttons["ホーム"].tap()
        showStudyMethods(app)
        app.buttons["openSessionAnswerLimit"].tap()
        app.buttons["sessionResponseMode"].tap()
        app.buttons["文字入力"].tap()
        app.buttons["閉じる"].tap()
        app.terminate(); app.launch()
        showStudyMethods(app)
        app.buttons["openSessionAnswerLimit"].tap()
        XCTAssertTrue(app.buttons["sessionResponseMode"].label.contains("文字入力"))
        app.buttons["閉じる"].tap()
        app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.textFields["typedAnswer"].waitForExistence(timeout: 10)
            || app.textViews["typedAnswer"].exists)
    }
    func create(_ app: XCUIApplication, question: String, answer: String) {
        app.tabBars.buttons["ライブラリ"].tap()
        let add = app.buttons["addNote"]
        XCTAssertTrue(add.waitForExistence(timeout: 15)); add.tap()
        let q = app.descendants(matching: .any)["questionInput"]
        scrollTo(q, app: app)
        XCTAssertTrue(q.waitForExistence(timeout: 5)); q.tap(); q.typeText(question)
        let a = app.descendants(matching: .any)["answerInput"]
        scrollTo(a, app: app)
        a.tap(); a.typeText(answer)
        app.buttons["saveNote"].tap()
        let folder = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'libraryDeck-' AND label CONTAINS %@", "マイデッキ")).firstMatch
        if folder.waitForExistence(timeout: 5), folder.value as? String == "折り畳み中" { folder.tap() }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", question)).firstMatch.waitForExistence(timeout: 5))
    }
    func scrollTo(_ element: XCUIElement, app: XCUIApplication) {
        // Form text fields scroll themselves into view when tapped, including
        // when the keyboard covers part of a large Dynamic Type form.
        if element.exists && [.textField, .textView].contains(element.elementType) { return }
        if app.keyboards.firstMatch.exists {
            if app.buttons["dismissBulkKeyboard"].exists { app.buttons["dismissBulkKeyboard"].tap() }
            else if let done = app.buttons.matching(NSPredicate(format: "label == %@", "完了")).allElementsBoundByIndex.first(where: { $0.isHittable }) { done.tap() }
        }
        var missingSearches = 0
        for _ in 0..<35 {
            var top = (app.navigationBars.allElementsBoundByIndex.map { $0.frame.maxY }.max() ?? app.frame.minY) + 8
            let progress = app.progressIndicators["sessionProgressBar"]
            if progress.exists { top = max(top, progress.frame.maxY + 8) }
            let fixedControl = element.exists && (element.identifier.hasPrefix("grade-") || element.identifier == "revealAnswer")
            if fixedControl && element.isHittable { return }
            var bottom = app.frame.maxY - 16
            if app.buttons["pauseStudy"].exists {
                let footer = app.buttons["grade-1"].exists ? app.buttons["grade-1"] : app.buttons["revealAnswer"]
                if footer.exists { bottom = min(bottom, footer.frame.minY - 8) }
            } else if app.tabBars.firstMatch.exists && app.tabBars.firstMatch.isHittable {
                bottom = min(bottom, app.tabBars.firstMatch.frame.minY - 8)
            }
            if element.exists && element.isHittable && element.frame.minY >= top && element.frame.maxY <= bottom { return }
            let down = element.exists ? element.frame.minY < top : missingSearches < 6
            if !element.exists { missingSearches += 1 }
            let low = top + 0.2 * max(40, bottom - top)
            let high = top + 0.8 * max(40, bottom - top)
            let start = (down ? low : high) / app.frame.height
            let end = (down ? high : low) / app.frame.height
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: start))
                .press(forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: end)))
        }
        XCTAssertTrue(element.exists && element.isHittable, "Required control must be visible")
    }
    func attach(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name
        image.lifetime = .keepAlways; add(image)
    }

    func testDetailedStatisticsPeriodsAndCommittedAnswerUpdates() {
        let app = app()
        create(app, question: "Stats first", answer: "One")
        create(app, question: "Stats second", answer: "Two")
        app.tabBars.buttons["ホーム"].tap()
        app.buttons["startRecommended"].tap()
        app.buttons["revealAnswer"].tap()
        scrollTo(app.buttons["grade-4"], app: app)
        app.buttons["grade-4"].tap()
        app.buttons["pauseStudy"].tap()
        app.tabBars.buttons["記録"].tap()
        let count = app.staticTexts["todayAnswerCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        XCTAssertTrue(count.label.contains("1回"))
        for period in ["週", "月", "日"] {
            let button = app.segmentedControls.buttons[period]
            scrollTo(button, app: app)
            button.tap()
            XCTAssertTrue(button.isSelected)
        }
        let numbers = app.buttons["期間ごとの数値を表示"]
        scrollTo(numbers, app: app)
        XCTAssertTrue(numbers.exists)
        numbers.tap()
        attach(app, "Issue9-accessible-period-values")
        app.tabBars.buttons["ホーム"].tap()
        app.buttons["resumeStudy"].tap()
        app.buttons["revealAnswer"].tap()
        scrollTo(app.buttons["grade-4"], app: app)
        app.buttons["grade-4"].tap()
        app.buttons["pauseStudy"].tap()
        app.tabBars.buttons["記録"].tap()
        scrollTo(count, app: app)
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        XCTAssertTrue(count.label.contains("2回"))
    }

    func testDeckContentsMoveAndCancelledThenConfirmedDeleteKeepDecks() {
        deckContentsScenario(accessibility: false)
    }

    func testDeckContentsLargestDynamicTypeMoveAndDeleteKeepsDecks() {
        deckContentsScenario(accessibility: true)
    }

    private func deckContentsScenario(accessibility: Bool) {
        let app = app()
        if accessibility {
            app.terminate()
            app.launchArguments.append("-study-test-accessibility")
            app.launch()
            XCTAssertTrue(app.tabBars.buttons["ライブラリ"].waitForExistence(timeout: 15))
            app.tabBars.buttons["ライブラリ"].tap()
        }
        create(app, question: "Bulk deck one", answer: "One")
        create(app, question: "Bulk deck two", answer: "Two")
        app.buttons["libraryActions"].tap(); app.buttons["createLibraryDeck"].tap()
        let name = app.textFields["deckNameInput"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap(); name.typeText("Destination")
        app.buttons["保存"].tap()
        let source = app.buttons["マイデッキの操作"]
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        source.tap(); app.buttons["デッキを編集"].tap()
        scrollTo(app.buttons["moveDeckContents"], app: app)
        app.buttons["moveDeckContents"].tap()
        scrollTo(app.buttons["deckContentsDestination"], app: app)
        app.buttons["deckContentsDestination"].tap()
        app.buttons["Destination"].tap()
        scrollTo(app.buttons["previewDeckContents"], app: app)
        app.buttons["previewDeckContents"].tap()
        scrollTo(app.staticTexts["deckContentsTargetCounts"], app: app)
        XCTAssertTrue(app.staticTexts["deckContentsTargetCounts"].label.contains("2ノート"))
        if accessibility { attach(app, "Issue41-largest-type-preview") }
        scrollTo(app.buttons["commitDeckContents"], app: app)
        app.buttons["commitDeckContents"].tap()
        app.buttons["2ノート・2枚を移動"].tap()
        scrollTo(app.staticTexts["deckContentsResult"], app: app)
        XCTAssertTrue(app.staticTexts["deckContentsResult"].waitForExistence(timeout: 5))
        scrollTo(app.buttons["デッキへ戻る"], app: app)
        app.buttons["デッキへ戻る"].tap()
        app.buttons["cancelDeckEditor"].tap()
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        let destination = app.buttons["Destinationの操作"]
        XCTAssertTrue(destination.exists)
        destination.tap(); app.buttons["デッキを編集"].tap()
        scrollTo(app.buttons["deleteDeckContents"], app: app)
        app.buttons["deleteDeckContents"].tap()
        scrollTo(app.buttons["previewDeckContents"], app: app)
        app.buttons["previewDeckContents"].tap()
        scrollTo(app.staticTexts["deckContentsTargetCounts"], app: app)
        XCTAssertTrue(app.staticTexts["deckContentsTargetCounts"].label.contains("2ノート"))
        scrollTo(app.buttons["commitDeckContents"], app: app)
        app.buttons["commitDeckContents"].tap()
        if app.buttons["キャンセル"].exists {
            app.buttons["キャンセル"].tap()
        } else {
            // Newer system popovers omit the cancel row; tapping the title
            // outside the confirmation dismisses it without executing deletion.
            app.navigationBars.firstMatch.staticTexts.firstMatch.tap()
        }
        XCTAssertFalse(app.staticTexts["deckContentsResult"].exists)
        scrollTo(app.buttons["commitDeckContents"], app: app)
        app.buttons["commitDeckContents"].tap()
        app.buttons["2ノート・2枚を削除"].tap()
        scrollTo(app.staticTexts["deckContentsResult"], app: app)
        XCTAssertTrue(app.staticTexts["deckContentsResult"].waitForExistence(timeout: 5))
        scrollTo(app.buttons["デッキへ戻る"], app: app)
        app.buttons["デッキへ戻る"].tap()
        app.buttons["cancelDeckEditor"].tap()
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue(destination.exists)
        XCTAssertFalse(app.staticTexts["Bulk deck one"].exists)
        XCTAssertFalse(app.staticTexts["Bulk deck two"].exists)
    }

    func testSessionShowsRemainingAnswersInsteadOfDailyGoal() {
        let app = app()
        create(app, question: "Progress test question", answer: "Progress test answer")
        create(app, question: "Progress test question 2", answer: "Progress test answer 2")
        app.tabBars.buttons["ホーム"].tap()
        XCTAssertFalse(app.buttons["openSessionAnswerLimit"].exists)
        XCTAssertTrue(app.buttons["startRecommended"].waitForExistence(timeout: 15))
        app.buttons["startRecommended"].tap()
        let remaining = app.staticTexts["remainingQuestions"]
        XCTAssertTrue(remaining.waitForExistence(timeout: 10))
        XCTAssertEqual(remaining.label, "上限まであと20回答")
        XCTAssertTrue(app.progressIndicators["sessionProgressBar"].exists)
        XCTAssertFalse(app.staticTexts["reviewGoalProgress"].exists)
        app.buttons["revealAnswer"].tap()
        app.buttons["grade-4"].tap()
        XCTAssertEqual(remaining.label, "上限まであと19回答")
        app.buttons["undoReview"].tap()
        XCTAssertEqual(remaining.label, "上限まであと20回答")
    }

    func testSharedHintsAllFormatsReverseExceptionAndCardReset() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-hints"]
        app.launch()
        XCTAssertTrue(app.buttons["startRecommended"].waitForExistence(timeout: 15)); app.buttons["startRecommended"].tap()
        var reverse = 0, hinted = 0, images = 0, clozes = 0
        for _ in 0..<7 {
            let question = app.staticTexts["reviewQuestion"]
            XCTAssertTrue(question.waitForExistence(timeout: 5))
            let toggle = app.buttons["toggleHint"]
            XCTAssertFalse(app.staticTexts["studyHint"].exists)
            if question.label == "Reverse question" {
                reverse += 1; XCTAssertFalse(toggle.exists)
            } else {
                hinted += 1; XCTAssertTrue(toggle.exists); scrollTo(toggle, app: app); toggle.tap()
                XCTAssertTrue(app.staticTexts["studyHint"].exists)
                XCTAssertFalse(app.staticTexts["modelAnswer"].exists)
                if question.label == "Hint imageOcclusion" {
                    images += 1; XCTAssertTrue(app.descendants(matching: .any)["reviewImage"].exists)
                    attach(app, "Issue47-image-mask-hint")
                }
                if question.label.contains("[") { clozes += 1 }
            }
            scrollTo(app.buttons["revealAnswer"], app: app); app.buttons["revealAnswer"].tap()
            XCTAssertFalse(toggle.exists)
            scrollTo(app.buttons["grade-4"], app: app); app.buttons["grade-4"].tap()
        }
        XCTAssertEqual(reverse, 1); XCTAssertEqual(hinted, 6)
        XCTAssertEqual(images, 2); XCTAssertEqual(clozes, 2)
    }

    func testHintEditorPreviewTypingPauseRestartUndoAndCardChange() {
        let app = app()
        create(app, question: "Hint question", answer: "Secret answer")
        app.staticTexts["Hint question"].firstMatch.tap()
        app.buttons["editNote"].tap()
        let hint = app.descendants(matching: .any)["hintInput"]
        for _ in 0..<8 where !hint.exists || !hint.isHittable || hint.frame.minY < app.navigationBars.firstMatch.frame.maxY || hint.frame.maxY > app.frame.maxY - 60 { app.swipeUp() }
        hint.tap(); hint.typeText("Recall the first letter")
        if app.buttons["完了"].exists { app.buttons["完了"].tap() }
        let preview = app.buttons["previewNote"]
        scrollTo(preview, app: app); preview.tap()
        let toggle = app.buttons["toggleHint"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["studyHint"].exists)
        toggle.tap(); XCTAssertEqual(app.staticTexts["studyHint"].label, "Recall the first letter")
        XCTAssertFalse(app.staticTexts["previewAnswer"].exists)
        toggle.tap(); XCTAssertFalse(app.staticTexts["studyHint"].exists)
        app.buttons["closePreview"].tap()
        app.buttons["closeEditor"].tap()
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["ライブラリ"].waitForExistence(timeout: 15))
        app.tabBars.buttons["ライブラリ"].tap()
        app.staticTexts["Hint question"].firstMatch.tap(); app.buttons["editNote"].tap()
        scrollTo(hint, app: app)
        XCTAssertEqual(hint.value as? String, "Recall the first letter")
        app.buttons["saveNote"].tap()
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["studyHint"].exists)
        app.segmentedControls["reviewModePicker"].buttons["文字入力"].tap()
        let draft = app.descendants(matching: .any)["typedAnswer"]
        draft.tap(); draft.typeText("My draft")
        toggle.tap(); XCTAssertFalse(app.staticTexts["modelAnswer"].exists)
        XCTAssertEqual(draft.value as? String, "My draft")
        toggle.tap(); toggle.tap()
        app.buttons["pauseStudy"].tap()
        app.buttons["resumeStudy"].tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["studyHint"].exists)
        XCTAssertEqual(draft.value as? String, "My draft")
        toggle.tap()
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["resumeStudy"].waitForExistence(timeout: 15)); app.buttons["resumeStudy"].tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5)); XCTAssertFalse(app.staticTexts["studyHint"].exists)
        XCTAssertEqual(draft.value as? String, "My draft")
        if app.buttons["完了"].exists { app.buttons["完了"].tap() }
        toggle.tap()
        attach(app, "Issue47-hint-expanded")
        app.buttons["revealAnswer"].tap()
        XCTAssertFalse(toggle.exists); XCTAssertFalse(app.staticTexts["studyHint"].exists)
        XCTAssertEqual(app.staticTexts["modelAnswer"].label, "Secret answer")
        scrollTo(app.buttons["grade-4"], app: app); app.buttons["grade-4"].tap()
        app.buttons["undoReview"].tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5)); XCTAssertFalse(app.staticTexts["studyHint"].exists)
        XCTAssertFalse(app.staticTexts["modelAnswer"].exists)
        app.buttons["revealAnswer"].tap()
        scrollTo(app.buttons["grade-4"], app: app); app.buttons["grade-4"].tap()
        XCTAssertFalse(app.staticTexts["studyHint"].exists)
    }

    func editNumber(_ app: XCUIApplication, id: String, text: String, done: Bool = true) {
        let field = app.textFields[id]
        for _ in 0..<25 where !field.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.7))
                .press(forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)))
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        app.buttons[id + "Clear"].tap()
        field.typeText(text)
        if done { app.buttons[id + "Done"].tap() }
    }

    func testNumericSettingsLargestTypeAndDarkMode() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-accessibility"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["設定"].waitForExistence(timeout: 15))
        app.tabBars.buttons["設定"].tap()
        app.buttons["settingsPace"].tap()
        editNumber(app, id: "dailyNewLimit", text: "200")
        XCTAssertTrue((app.textFields["dailyNewLimit"].value as? String)?.contains("200") == true)
        XCTAssertEqual(app.textFields["dailyNewLimit"].label, "1日の新規上限")
        attach(app, "Issue42-largest-type-dark")
    }

    func testNumericSettingsDirectInputValidationCancellationAndRelaunch() {
        let app = app()
        XCTAssertTrue(app.tabBars.buttons["設定"].waitForExistence(timeout: 15))
        app.tabBars.buttons["設定"].tap()
        app.buttons["settingsPace"].tap()
        for value in ["200", "10", "0", "500"] {
            editNumber(app, id: "dailyNewLimit", text: value)
            XCTAssertTrue((app.textFields["dailyNewLimit"].value as? String)?.contains(value) == true)
        }
        editNumber(app, id: "dailyNewLimit", text: "501")
        XCTAssertTrue(app.staticTexts["dailyNewLimitError"].exists)
        app.buttons["dailyNewLimitCancel"].tap()
        XCTAssertTrue((app.textFields["dailyNewLimit"].value as? String)?.contains("500") == true)
        editNumber(app, id: "dailyNewLimit", text: "200", done: false)
        app.buttons["dailyNewLimitCancel"].tap()
        XCTAssertTrue((app.textFields["dailyNewLimit"].value as? String)?.contains("500") == true)
        for value in ["200", "1", "500"] { editNumber(app, id: "dailyGoal", text: value) }
        let toggle = app.switches["dailyGoalToggle"]
        for _ in 0..<5 where toggle.frame.minY < 100 { app.swipeDown() }
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.textFields["dailyGoal"])
        waitForExpectations(timeout: 5)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap(); XCTAssertTrue((app.textFields["dailyGoal"].value as? String)?.contains("500") == true)
        for value in ["0", "23"] { editNumber(app, id: "dayStartHour", text: value) }
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["settingsReview"].tap()
        for value in ["80", "90", "97"] { editNumber(app, id: "desiredRetention", text: value) }
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["設定"].waitForExistence(timeout: 15))
        app.tabBars.buttons["設定"].tap()
        app.buttons["settingsPace"].tap()
        XCTAssertTrue((app.textFields["dailyNewLimit"].value as? String)?.contains("500") == true)
        XCTAssertTrue((app.textFields["dailyGoal"].value as? String)?.contains("500") == true)
        let field = app.textFields["dayStartHour"]
        for _ in 0..<25 where !field.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.7))
                .press(forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)))
        }
        XCTAssertTrue((field.value as? String)?.contains("23") == true)
        attach(app, "Issue42-numeric-settings")
    }

    func testNewLimitNavigationRefreshAndRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-daily-widget"]
        app.launch()
        app.tabBars.buttons["設定"].tap()
        app.buttons["settingsPace"].tap()
        let limit = app.textFields["dailyNewLimit"]
        XCTAssertTrue(limit.waitForExistence(timeout: 5))
        editNumber(app, id: "dailyNewLimit", text: "0")
        app.tabBars.buttons["ホーム"].tap()
        let change = app.buttons["changeNewLimit"]
        scrollTo(change, app: app)
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["newLimitRemaining"].label.contains("1枚"))
        attach(app, "Issue36-limit-reached")
        change.tap()
        XCTAssertTrue(app.navigationBars["学習ペース"].waitForExistence(timeout: 5))
        editNumber(app, id: "dailyNewLimit", text: "1")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["startRecommended"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["startRecommended"].isEnabled)
        XCTAssertFalse(app.buttons["changeNewLimit"].exists)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["startRecommended"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["startRecommended"].isEnabled)
    }

    func testInterruptedReviewPrimaryResumesRevealedDraftWithoutConfirmation() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-notification-due"]
        app.launch()
        let start = app.buttons["startRecommended"]
        XCTAssertTrue(start.waitForExistence(timeout: 15)); start.tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        let question = app.staticTexts["reviewQuestion"].label
        app.segmentedControls.buttons["文字入力"].tap()
        let input = app.descendants(matching: .any)["typedAnswer"]
        input.tap(); input.typeText("Review draft")
        if app.keyboards.firstMatch.exists { app.buttons["完了"].firstMatch.tap() }
        app.buttons["revealAnswer"].tap()
        app.buttons["pauseStudy"].tap()
        XCTAssertTrue(app.buttons["resumeStudy"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "resumeStudy").count, 1)
        XCTAssertFalse(app.staticTexts["dueCount"].exists)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["resumeStudy"].waitForExistence(timeout: 15))
        app.buttons["resumeStudy"].tap()
        XCTAssertFalse(app.buttons["復習するへ切り替える"].exists)
        XCTAssertTrue(app.buttons["grade-3"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["reviewQuestion"].label, question)
        XCTAssertTrue(app.staticTexts["Review draft"].exists)
    }

    func testHomeLightAccessibilityAudit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-notification-due"]
        app.launch()
        XCTAssertTrue(app.buttons["startRecommended"].waitForExistence(timeout: 15))
        attach(app, "Issue31-home-light")
        try app.performAccessibilityAudit(for: [.contrast, .textClipped, .sufficientElementDescription, .hitRegion]) { issue in
            guard let element = issue.element else {
                if issue.auditType == .contrast {
                    let note = XCTAttachment(string: "Unbound system contrast node. Review the attached viewport screenshot; identified app elements are audited separately.")
                    note.lifetime = .keepAlways; self.add(note)
                    return true
                }
                return false
            }
            if !element.exists || !element.isHittable { return true }
            let top = app.navigationBars.firstMatch.frame.maxY, bottom = app.tabBars.firstMatch.frame.minY
            let viewport = CGRect(x: app.frame.minX, y: top, width: app.frame.width, height: max(0, bottom - top))
            return !viewport.contains(element.frame)
        }
    }

    func testHomeParentDeckAndMultipleTagsApplyResetAndMixedMode() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-home-filters"]
        app.launch()
        XCTAssertTrue(app.buttons["openStudyFilter"].waitForExistence(timeout: 15))
        app.buttons["openStudyFilter"].tap()
        app.buttons["studyDeckPicker"].tap(); app.buttons["マイデッキ"].tap()
        for tag in ["A", "B"] {
            app.switches["studyTag-\(tag)"].coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        app.buttons["applyStudyFilter"].tap()
        XCTAssertTrue(app.staticTexts["newCount"].label.contains("1枚"))
        showStudyMethods(app)
        XCTAssertFalse(app.buttons["start-review"].isEnabled)
        scrollTo(app.buttons["start-mixed"], app: app); app.buttons["start-mixed"].tap()
        XCTAssertTrue(app.staticTexts["reviewQuestion"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["reviewQuestion"].label, "Both tags")
        app.buttons["pauseStudy"].tap()
        let filter = app.buttons["openStudyFilter"]
        for _ in 0..<8 where !filter.exists || !filter.isHittable { app.swipeDown() }
        filter.tap(); app.buttons["resetStudyFilter"].tap()
        app.buttons["applyStudyFilter"].tap()
        showStudyMethods(app)
        scrollTo(app.buttons["start-new"], app: app)
        XCTAssertTrue(app.buttons["start-new"].label.contains("3枚"))
        app.swipeDown()
        app.buttons["resumeStudy"].tap()
        XCTAssertTrue(app.staticTexts["reviewQuestion"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["reviewQuestion"].label, "Both tags")
    }
    func testHomeAccessibilityDarkLargestTextAndAddSave() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-notification-due", "-study-test-accessibility", "-study-test-reduce-motion"]
        app.launch()
        XCTAssertTrue(app.buttons["openStudyFilter"].waitForExistence(timeout: 15))
        let review = app.buttons["startRecommended"]
        scrollTo(review, app: app); XCTAssertTrue(review.isHittable)
        attach(app, "Issue31-home-dark-largest-type")
        let filter = app.buttons["openStudyFilter"]
        for _ in 0..<8 where !filter.exists || !filter.isHittable { app.swipeDown() }
        filter.tap()
        XCTAssertTrue(app.buttons["applyStudyFilter"].waitForExistence(timeout: 5))
        attach(app, "Issue31-filter-dark-largest-type")
        app.buttons["cancelStudyFilter"].tap()
        app.buttons["addHomeNote"].tap()
        let q = app.descendants(matching: .any)["questionInput"]
        scrollTo(q, app: app); q.tap(); q.typeText("Home added")
        let a = app.descendants(matching: .any)["answerInput"]
        scrollTo(a, app: app); a.tap(); a.typeText("Home answer")
        app.buttons["saveNote"].tap()
        XCTAssertTrue(app.buttons["addHomeNote"].waitForExistence(timeout: 5))
        app.tabBars.buttons["ライブラリ"].tap()
        XCTAssertTrue(app.staticTexts["Home added"].waitForExistence(timeout: 5))
    }

    func testHomeEmptyWaitingAndModeSwitchCancellation() {
        let app = app()
        XCTAssertTrue(app.buttons["addFirstHomeNote"].waitForExistence(timeout: 15))
        showStudyMethods(app)
        XCTAssertFalse(app.buttons["start-new"].isEnabled)
        scrollTo(app.buttons["start-mixed"], app: app); XCTAssertFalse(app.buttons["start-mixed"].isEnabled)
        create(app, question: "State question", answer: "State answer")
        app.tabBars.buttons["ホーム"].tap()
        showStudyMethods(app)
        XCTAssertFalse(app.buttons["start-review"].isEnabled); XCTAssertTrue(app.buttons["start-new"].isEnabled)
        scrollTo(app.buttons["start-new"], app: app); app.buttons["start-new"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        app.buttons["pauseStudy"].tap()
        showStudyMethods(app)
        scrollTo(app.buttons["start-mixed"], app: app); app.buttons["start-mixed"].tap()
        XCTAssertTrue(app.buttons["復習＋新規へ切り替える"].waitForExistence(timeout: 5))
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["キャンセル", "Cancel"])).firstMatch
        if cancel.exists { cancel.tap() }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.1)).tap() }
        let resume = app.buttons["resumeStudy"]
        for _ in 0..<8 where !resume.exists || !resume.isHittable { app.swipeDown() }
        XCTAssertEqual(app.buttons.matching(identifier: "resumeStudy").count, 1)
        resume.tap()
        XCTAssertFalse(app.buttons["新しく覚えるへ切り替える"].exists)
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        app.buttons["revealAnswer"].tap(); app.buttons["grade-1"].tap(); app.buttons["pauseStudy"].tap()
        for _ in 0..<3 { app.swipeDown() }
        XCTAssertFalse(app.buttons["resumeStudy"].exists)
        XCTAssertTrue(app.buttons["completeStudy"].exists)
        let waiting = app.staticTexts["nextShortReview"]
        scrollTo(waiting, app: app); XCTAssertTrue(waiting.exists)
        showStudyMethods(app)
        scrollTo(app.buttons["start-new"], app: app)
        XCTAssertFalse(app.buttons["start-new"].isEnabled)
        scrollTo(app.buttons["start-mixed"], app: app)
        XCTAssertFalse(app.buttons["start-mixed"].isEnabled)
        attach(app, "Issue30-short-review-waiting")
        // Remain on Home without polling-triggering gestures or tab changes.
        let dueResume = app.buttons["resumeStudy"]
        XCTAssertTrue(dueResume.waitForExistence(timeout: 75))
        dueResume.tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["reviewQuestion"].label, "State question")
        XCTAssertTrue(app.buttons["undoReview"].isEnabled)
    }

    func testReviewHeroVisibleWithoutScrollingAndHomeAddCancel() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-notification-due"]
        app.launch()
        let review = app.buttons["startRecommended"]
        XCTAssertTrue(review.waitForExistence(timeout: 15)); XCTAssertTrue(review.isHittable)
        XCTAssertLessThan(review.frame.maxY, app.tabBars.firstMatch.frame.minY)
        XCTAssertTrue(app.staticTexts["dueCount"].label.contains("1枚"))
        attach(app, "Issue29-review-first-home")
        app.buttons["addHomeNote"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["questionInput"].waitForExistence(timeout: 5))
        app.buttons["closeEditor"].tap()
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.tap()
        if app.buttons["復習するへ切り替える"].exists { app.buttons["復習するへ切り替える"].tap() }
        XCTAssertTrue(app.staticTexts["reviewQuestion"].waitForExistence(timeout: 5))
    }

    func testHomeFilterCancelApplyRestartResetPreservesInterruptedDraft() {
        let app = app()
        create(app, question: "Filter question", answer: "Filter answer")
        app.buttons["libraryActions"].tap(); app.buttons["createLibraryDeck"].tap()
        app.textFields["deckNameInput"].tap(); app.textFields["deckNameInput"].typeText("Empty deck")
        app.buttons["保存"].tap()
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.staticTexts["reviewQuestion"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["文字入力"].tap()
        let input = app.descendants(matching: .any)["typedAnswer"]
        input.tap(); input.typeText("Preserved draft")
        if app.keyboards.firstMatch.exists { app.buttons["完了"].firstMatch.tap() }
        app.buttons["pauseStudy"].tap()
        func assertNewCount(_ count: Int) {
            showStudyMethods(app)
            let countLabel = app.buttons["start-new"]
            scrollTo(countLabel, app: app)
            XCTAssertTrue(countLabel.label.contains("\(count)枚"))
        }
        func selectEmpty() {
            let filter = app.buttons["openStudyFilter"]
            for _ in 0..<8 where !filter.isHittable { app.swipeDown() }
            filter.tap()
            app.buttons["studyDeckPicker"].tap(); app.buttons["Empty deck"].tap()
        }
        selectEmpty(); app.buttons["cancelStudyFilter"].tap()
        assertNewCount(1)
        selectEmpty(); app.buttons["applyStudyFilter"].tap()
        assertNewCount(0)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["resumeStudy"].waitForExistence(timeout: 15))
        assertNewCount(0)
        let resume = app.buttons["resumeStudy"]
        for _ in 0..<8 where !resume.isHittable { app.swipeDown() }
        resume.tap()
        XCTAssertFalse(app.buttons["新しく覚えるへ切り替える"].exists)
        XCTAssertTrue(input.waitForExistence(timeout: 5)); XCTAssertEqual(input.value as? String, "Preserved draft")
        app.buttons["pauseStudy"].tap(); app.buttons["openStudyFilter"].tap()
        app.buttons["resetStudyFilter"].tap(); app.buttons["applyStudyFilter"].tap()
        assertNewCount(1)
    }

    func testOptimizationInsufficientHistoryDoesNotChangeSettings() {
        let app = app()
        app.tabBars.buttons["設定"].tap()
        app.buttons["settingsReview"].tap()
        let open = app.buttons["openFSRSOptimization"]
        scrollTo(open, app: app); open.tap()
        XCTAssertTrue(app.staticTexts["optimizationStatus"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["optimizationStatus"].label.contains("標準"))
        app.buttons["computeFSRSParameters"].tap()
        XCTAssertTrue(app.staticTexts["optimizationFailure"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["optimizationFailure"].label.contains("400件"))
        XCTAssertFalse(app.buttons["resetFSRSParameters"].isEnabled)
        app.terminate(); app.launch()
        app.tabBars.buttons["設定"].tap(); app.buttons["settingsReview"].tap()
        scrollTo(open, app: app); open.tap()
        XCTAssertTrue(app.staticTexts["optimizationStatus"].label.contains("標準"))
    }

    func testForecastPeriodDeckAndAccessibleCountsLeaveLearningUnchanged() {
        let app = app()
        create(app, question: "Forecast new", answer: "A")
        app.tabBars.buttons["記録"].tap()
        app.buttons["openReviewForecast"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["forecastScheduled"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["forecastAnswers"].exists)
        app.segmentedControls["forecastPeriod"].buttons["30日"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["forecastScheduled"].waitForExistence(timeout: 15))
        app.buttons["forecastDeck"].tap(); app.buttons["マイデッキ"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["forecastAnswers"].waitForExistence(timeout: 15))
        attach(app, "forecast-normal-30-days")
        app.tabBars.buttons["ホーム"].tap()
        XCTAssertTrue(app.staticTexts["newCount"].label.contains("1枚"))
        app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
    }

    func testLibrarySelectionExitSearchAndCancelKeepTargets() {
        let app = app()
        create(app, question: "Selection one", answer: "One")
        create(app, question: "Selection two", answer: "Two")
        func enterSelection() {
            app.swipeDown()
            let actions = app.buttons["libraryActions"]
            for _ in 0..<4 where !actions.isHittable { app.swipeDown() }
            actions.tap()
            XCTAssertTrue(app.buttons["selectLibraryCards"].waitForExistence(timeout: 5))
            app.buttons["selectLibraryCards"].tap()
        }
        XCTAssertFalse(app.buttons["openBulkManagement"].exists)
        enterSelection()
        XCTAssertFalse(app.buttons["openBulkManagement"].isEnabled)
        app.buttons["finishLibrarySelection"].tap()
        XCTAssertFalse(app.buttons["openBulkManagement"].exists)
        enterSelection()
        for _ in 0..<4 where !app.staticTexts["Selection one"].exists { app.swipeUp() }
        app.staticTexts["Selection one"].tap()
        app.buttons["openBulkManagement"].tap()
        app.buttons["closeBulkManagement"].tap()
        XCTAssertTrue(app.staticTexts["bulkSelectionCount"].label.contains("1枚"))
        let search = app.searchFields.firstMatch
        search.tap(); search.typeText("two")
        // iOS 26 hides navigation items while searching; the selection-only action remains visible.
        XCTAssertFalse(app.buttons["openBulkManagement"].isEnabled)
        app.staticTexts["Selection two"].tap()
        XCTAssertTrue(app.buttons["openBulkManagement"].isEnabled)
    }

    func testBulkSelectionTagsMoveSuspendResumeAndConfirmedDeleteKeepHistory() {
        let app = app()
        create(app, question: "Bulk one", answer: "Answer one")
        create(app, question: "Bulk two", answer: "Answer two")
        app.buttons["libraryActions"].tap(); app.buttons["createLibraryDeck"].tap()
        app.textFields["deckNameInput"].tap(); app.textFields["deckNameInput"].typeText("Bulk destination")
        app.buttons["保存"].tap()
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        app.buttons["revealAnswer"].tap(); app.buttons["grade-4"].tap(); app.buttons["pauseStudy"].tap()
        app.tabBars.buttons["ライブラリ"].tap()
        func open(all: Bool = true) {
            app.buttons["libraryActions"].tap()
            app.buttons["selectLibraryCards"].tap()
            if all { app.buttons["選択"].tap(); app.buttons["selectAllLibraryCards"].tap() } else { app.staticTexts["Bulk one"].tap() }
            XCTAssertTrue(app.staticTexts["bulkSelectionCount"].label.contains(all ? "2枚" : "1枚"))
            app.buttons["openBulkManagement"].tap()
        }
        func choose(_ title: String) {
            app.buttons["bulkOperation"].tap(); app.buttons[title].tap()
        }
        func previewAndApply(_ count: String) {
            scrollTo(app.buttons["previewBulkEdit"], app: app); app.buttons["previewBulkEdit"].tap()
            XCTAssertTrue(app.staticTexts["bulkChangeCounts"].label.contains(count))
            scrollTo(app.buttons["applyBulkEdit"], app: app); app.buttons["applyBulkEdit"].tap()
            XCTAssertTrue(app.staticTexts["bulkResult"].waitForExistence(timeout: 5))
            app.buttons["closeBulkResult"].tap()
        }
        open(all: false); choose("停止"); previewAndApply("1枚")
        XCTAssertTrue(app.staticTexts["一問一答 · 停止中"].exists)
        open(all: false); choose("再開"); previewAndApply("1枚")
        XCTAssertFalse(app.staticTexts["一問一答 · 停止中"].exists)
        open(); choose("タグ追加")
        app.textFields["bulkTagInput"].tap(); app.textFields["bulkTagInput"].typeText("Shared,shared")
        previewAndApply("2枚")
        open(); choose("タグ除去")
        app.switches["Shared"].coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        previewAndApply("2枚")
        open()
        app.buttons["bulkDestination"].tap(); app.buttons["Bulk destination"].tap()
        previewAndApply("2枚")
        XCTAssertTrue(app.staticTexts["Bulk destination"].exists)
        open(); choose("ノート削除")
        app.buttons["previewBulkEdit"].tap()
        XCTAssertTrue(app.staticTexts["bulkTargetCounts"].label.contains("2ノート・2枚"))
        scrollTo(app.buttons["applyBulkEdit"], app: app); app.buttons["applyBulkEdit"].tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["キャンセル", "Cancel"])).firstMatch
        XCTAssertTrue(app.buttons["confirmBulkDelete"].firstMatch.waitForExistence(timeout: 5))
        if cancel.exists { cancel.tap() }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.8)).tap() }
        XCTAssertFalse(app.buttons["confirmBulkDelete"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["bulkResult"].exists)
        app.buttons["applyBulkEdit"].tap(); app.buttons["confirmBulkDelete"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["bulkResult"].waitForExistence(timeout: 5)); app.buttons["closeBulkResult"].tap()
        XCTAssertTrue(app.staticTexts["カードがありません"].waitForExistence(timeout: 5))
        app.terminate(); app.launch()
        app.tabBars.buttons["記録"].tap()
        XCTAssertTrue(app.staticTexts["todayAnswerCount"].label.contains("1回"))
    }

    func testReviewAppearanceSelectionRestartAndAnswerOrder() {
        let app = app()
        create(app, question: "Appearance question", answer: "Appearance answer")
        app.tabBars.buttons["設定"].tap()
        app.buttons["settingsAppearance"].tap()
        let size = app.buttons["reviewTextSize"]
        scrollTo(size, app: app); size.tap(); app.buttons["特大"].tap()
        let image = app.buttons["reviewImageDisplay"]
        scrollTo(image, app: app); image.tap(); app.buttons["非表示"].tap()
        let order = app.switches["reviewAnswerFirst"]
        scrollTo(order, app: app); order.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(order.value as? String, "1")
        app.terminate(); app.launch()
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        let q = app.staticTexts["reviewQuestion"], a = app.staticTexts["modelAnswer"]
        XCTAssertTrue(q.waitForExistence(timeout: 5)); XCTAssertFalse(a.exists)
        scrollTo(app.buttons["revealAnswer"], app: app); app.buttons["revealAnswer"].tap()
        XCTAssertTrue(a.waitForExistence(timeout: 5)); XCTAssertLessThan(a.frame.minY, q.frame.minY)
        attach(app, "Issue5-answer-first-extra-large")
        app.buttons["pauseStudy"].tap(); app.terminate(); app.launch()
        app.tabBars.buttons["ホーム"].tap(); app.buttons["resumeStudy"].tap()
        XCTAssertTrue(a.waitForExistence(timeout: 5)); XCTAssertLessThan(a.frame.minY, q.frame.minY)
        scrollTo(app.buttons["grade-4"], app: app); app.buttons["grade-4"].tap()
        XCTAssertTrue(app.buttons["undoReview"].isEnabled)
        app.buttons["undoReview"].tap(); XCTAssertEqual(q.label, "Appearance question")
    }

    func testReviewGesturesDefaultOffDirectionsUndoAndRestart() {
        let app = app()
        createSwipeCard(app, question: "Swipe question", answer: "Swipe answer")
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["reviewSwipeHandle"].exists)
        app.buttons["pauseStudy"].tap()
        enableReviewSwipes(app)
        app.terminate(); app.launch()
        app.buttons["resumeStudy"].tap()
        let answer = app.staticTexts["modelAnswer"]
        // Before reveal the card cannot grade or expose an answer via dragging.
        dragReview(app.staticTexts["reviewQuestion"], dx: 130, dy: 0)
        XCTAssertFalse(answer.exists)
        app.buttons["revealAnswer"].tap()
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["reviewSwipeHandle"].exists, "Short content allows all axes directly")
        attach(app, "Issue204-short-before")
        for (index, delta) in [(130.0, 45.0), (-130, 45), (45, -130), (45, 130)].enumerated() {
            dragReview(answer, dx: delta.0, dy: delta.1)
            XCTAssertTrue(app.buttons["undoReview"].isEnabled, "Direction \(index) must grade")
            attach(app, "Issue204-short-after-\(index)")
            app.buttons["undoReview"].tap()
            XCTAssertFalse(answer.exists)
            app.buttons["revealAnswer"].tap()
            XCTAssertTrue(answer.waitForExistence(timeout: 5))
        }
        dragReview(answer, dx: 35, dy: 0)
        XCTAssertFalse(app.buttons["undoReview"].isEnabled)
        dragReview(answer, dx: 110, dy: 110)
        XCTAssertFalse(app.buttons["undoReview"].isEnabled)
        let selectionStart = answer.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        selectionStart.press(forDuration: 0.7, thenDragTo: selectionStart.withOffset(CGVector(dx: 0, dy: -130)))
        XCTAssertFalse(app.buttons["undoReview"].isEnabled, "Long press/selection must never grade")
        XCTAssertTrue(answer.exists)
        app.buttons["grade-4"].tap()
        XCTAssertTrue(app.buttons["undoReview"].isEnabled)
        app.buttons["undoReview"].tap()
        app.buttons["pauseStudy"].tap(); app.tabBars.buttons["記録"].tap()
        app.buttons["openStatisticsDetails"].tap()
        scrollTo(app.descendants(matching: .any)["todayAnswerCount"], app: app)
        XCTAssertTrue(app.descendants(matching: .any)["todayAnswerCount"].label.contains("0回"))
    }

    private func createSwipeCard(_ app: XCUIApplication, question: String, answer: String) {
        app.tabBars.buttons["ライブラリ"].tap(); app.buttons["addNote"].tap()
        let q = app.descendants(matching: .any)["questionInput"]
        scrollTo(q, app: app)
        XCTAssertTrue(q.waitForExistence(timeout: 5)); q.tap(); q.typeText(question)
        let done = app.buttons.matching(NSPredicate(format: "label == %@", "完了")).firstMatch
        if done.exists { done.tap() }
        let a = app.descendants(matching: .any)["answerInput"]
        scrollTo(a, app: app)
        a.tap(); a.typeText(answer)
        if done.exists { done.tap() }
        app.buttons["saveNote"].tap()
        XCTAssertTrue(app.buttons["addNote"].waitForExistence(timeout: 5))
    }

    private func enableReviewSwipes(_ app: XCUIApplication) {
        app.tabBars.buttons["設定"].tap()
        app.buttons["settingsAppearance"].tap()
        let toggle = app.switches["reviewGesturesToggle"]
        scrollTo(toggle, app: app)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        app.tabBars.buttons["ホーム"].tap()
    }
    private func dragReview(_ element: XCUIElement, dx: Double, dy: Double) {
        // Short answer text has a narrow intrinsic AX frame. Keep the complete
        // drag on-screen while starting on its card row (never a footer button).
        let center = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let start = center.withOffset(CGVector(dx: max(0, 150 - element.frame.midX), dy: 0))
        start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)))
    }

    func testLongCardScrollHorizontalAndCompactVerticalGrades() {
        let app = app()
        let answer = (1...18).map { "Line \($0): Read this explanation before grading." }.joined(separator: "\n")
        createSwipeCard(app, question: "Long swipe question", answer: answer)
        enableReviewSwipes(app)
        app.buttons["startRecommended"].tap(); app.buttons["revealAnswer"].tap()
        let handle = app.descendants(matching: .any)["reviewSwipeHandle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        XCTAssertEqual(handle.frame.height, 52, accuracy: 1)
        let fixedFrame = handle.frame
        attach(app, "Issue204-long-before-scroll")
        let surface = app.scrollViews.firstMatch
        for _ in 0..<4 { surface.swipeUp() }
        XCTAssertFalse(app.buttons["undoReview"].isEnabled)
        XCTAssertEqual(handle.frame.minY, fixedFrame.minY, accuracy: 1)
        attach(app, "Issue204-long-bottom-after-scroll")
        for _ in 0..<4 { surface.swipeDown() }
        XCTAssertFalse(app.buttons["undoReview"].isEnabled)
        attach(app, "Issue204-long-top-after-scroll")
        for (dx, dy) in [(0.0, -140.0), (0, 120)] {
            dragReview(handle, dx: dx, dy: dy)
            XCTAssertTrue(app.buttons["undoReview"].isEnabled)
            app.buttons["undoReview"].tap(); app.buttons["revealAnswer"].tap()
            XCTAssertTrue(handle.waitForExistence(timeout: 5))
        }
        for dx in [-130.0, 130] {
            dragReview(app.staticTexts["reviewQuestion"], dx: dx, dy: 0)
            XCTAssertTrue(app.buttons["undoReview"].isEnabled)
            app.buttons["undoReview"].tap(); app.buttons["revealAnswer"].tap()
        }
        // Dragging a grade button must never become a swipe grade.
        dragReview(app.buttons["grade-3"], dx: 0, dy: -140)
        XCTAssertFalse(app.buttons["undoReview"].isEnabled)
        app.buttons["pauseStudy"].tap(); app.tabBars.buttons["記録"].tap()
        app.buttons["openStatisticsDetails"].tap()
        scrollTo(app.descendants(matching: .any)["todayAnswerCount"], app: app)
        XCTAssertTrue(app.descendants(matching: .any)["todayAnswerCount"].label.contains("0回"))
    }

    func testNewLongTermDueShowsModeGuidanceAndKeepsUndo() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-new-review-due"]
        app.launch()
        XCTAssertTrue(app.staticTexts["reviewEmptyTitle"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["reviewEmptyTitle"].label, "今回の新規学習は完了しました")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "復習期限に達したカードは「復習する」")).firstMatch.exists)
        XCTAssertTrue(app.buttons["undoReview"].isEnabled)
        let finish = app.buttons["finishReview"]
        XCTAssertTrue(finish.isHittable)
        XCTAssertGreaterThanOrEqual(finish.frame.width, app.frame.width * 0.8)
        XCTAssertGreaterThan(finish.frame.minY, app.frame.height * 0.7)
        attach(app, "PR46-new-long-term-due")
        app.buttons["undoReview"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["reviewQuestion"].label, "Long-term review")
    }

    func testWaitingEmptyStateInDarkLargestTypeCanFinish() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-accessibility"]
        app.launch()
        create(app, question: "Waiting question", answer: "Answer")
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        scrollTo(app.buttons["revealAnswer"], app: app); app.buttons["revealAnswer"].tap()
        scrollTo(app.buttons["grade-1"], app: app); app.buttons["grade-1"].tap()
        XCTAssertTrue(app.staticTexts["reviewEmptyTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["reviewEmptyTitle"].label, "今出題できるカードはありません")
        scrollTo(app.staticTexts["reviewNextShortDue"], app: app)
        XCTAssertTrue(app.staticTexts["reviewNextShortDue"].exists)
        XCTAssertTrue(app.buttons["finishReview"].isHittable)
        let fixedFrame = app.buttons["finishReview"].frame
        app.swipeDown()
        XCTAssertEqual(app.buttons["finishReview"].frame.minY, fixedFrame.minY, accuracy: 2)
        XCTAssertGreaterThanOrEqual(fixedFrame.width, app.frame.width * 0.8)
        attach(app, "Issue37-waiting-dark-largest-type")
        app.buttons["finishReview"].tap()
        XCTAssertTrue(app.tabBars.buttons["ホーム"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["resumeStudy"].exists)
    }

    func testFinishEmptySessionKeepsUndoUntilCompletion() {
        let app = app()
        create(app, question: "Finish question", answer: "Answer")
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        app.buttons["revealAnswer"].tap(); app.buttons["grade-4"].tap()
        XCTAssertTrue(app.staticTexts["reviewEmptyTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["reviewEmptyTitle"].label, "今回はここまで")
        XCTAssertEqual(app.buttons["pauseStudy"].label, "閉じる")
        XCTAssertGreaterThan(app.staticTexts["reviewEmptyTitle"].frame.minY, app.frame.height * 0.25)
        XCTAssertGreaterThanOrEqual(app.buttons["finishReview"].frame.height, 56)
        XCTAssertGreaterThanOrEqual(app.buttons["finishReview"].frame.width, app.frame.width * 0.8)
        XCTAssertGreaterThan(app.buttons["finishReview"].frame.minY, app.frame.height * 0.7)
        attach(app, "Issue37-complete")
        XCTAssertFalse(app.buttons["startAnotherSession"].exists)
        XCTAssertTrue(app.buttons["undoReview"].isEnabled)
        app.buttons["undoReview"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        app.buttons["revealAnswer"].tap(); app.buttons["grade-4"].tap()
        app.buttons["finishReview"].tap()
        XCTAssertTrue(app.tabBars.buttons["ホーム"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["resumeStudy"].exists)
        XCTAssertFalse(app.buttons["completeStudy"].exists)
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["ホーム"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["resumeStudy"].exists)
    }

    func testCreateLearnUndoRestartEditAndDelete() {
        let app = app()
        create(app, question: "Capital of Japan?", answer: "Tokyo")
        attach(app, "Phase1-library")
        app.tabBars.buttons["ホーム"].tap()
        app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.staticTexts["reviewQuestion"].waitForExistence(timeout: 5))
        app.buttons["revealAnswer"].tap()
        XCTAssertEqual(app.staticTexts["modelAnswer"].label, "Tokyo")
        attach(app, "Phase1-answer")
        app.buttons["grade-4"].tap()
        XCTAssertTrue(app.buttons["undoReview"].isEnabled)
        app.buttons["undoReview"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        app.buttons["revealAnswer"].tap()
        app.buttons["grade-4"].tap()
        app.buttons["pauseStudy"].tap()
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["completeStudy"].waitForExistence(timeout: 15))
        app.tabBars.buttons["ライブラリ"].tap()
        app.staticTexts["Capital of Japan?"].tap()
        let due = app.descendants(matching: .any)["noteDue"]
        XCTAssertTrue(due.waitForExistence(timeout: 5))
        let savedDue = due.label
        app.buttons["editNote"].tap()
        let question = app.descendants(matching: .any)["questionInput"]
        scrollTo(question, app: app)
        question.tap(); question.typeText(" Updated")
        let editedQuestion = question.value as! String
        XCTAssertTrue(editedQuestion.contains("Updated"))
        app.buttons["saveNote"].tap()
        app.buttons["復習予定を維持して保存"].tap()
        XCTAssertTrue(app.staticTexts[editedQuestion].waitForExistence(timeout: 5))
        XCTAssertEqual(due.label, savedDue)
        app.swipeUp()
        app.buttons["カードを削除"].tap(); app.buttons["削除"].tap()
        XCTAssertTrue(app.buttons["addNote"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts[editedQuestion].exists)
    }

    func testTypingDraftSurvivesProcessRestartAndModeChange() {
        let app = app()
        create(app, question: "Write the capital", answer: "Tokyo")
        app.tabBars.buttons["ホーム"].tap(); showStudyMethods(app); app.buttons["start-mixed"].tap()
        XCTAssertTrue(app.staticTexts["reviewQuestion"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["文字入力"].tap()
        let input = app.descendants(matching: .any)["typedAnswer"]
        scrollTo(input, app: app)
        input.tap(); input.typeText("My draft")
        // A background transition flushes buffered input. Immediate force-kill
        // within the debounce window cannot guarantee an OS lifecycle callback.
        XCUIDevice.shared.press(.home)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["resumeStudy"].waitForExistence(timeout: 15))
        app.buttons["resumeStudy"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "My draft")
        app.segmentedControls.buttons["頭の中で回答"].tap()
        app.segmentedControls.buttons["文字入力"].tap()
        XCTAssertEqual(input.value as? String, "My draft")
        app.buttons["revealAnswer"].tap()
        attach(app, "Phase1-typing-restored")
        XCTAssertGreaterThanOrEqual(app.buttons["grade-3"].frame.height, 56)
        app.buttons["grade-3"].tap(); app.buttons["pauseStudy"].tap()
        app.tabBars.buttons["記録"].tap()
        let count = app.staticTexts["todayAnswerCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("1回"))
    }

    func testReviewActionsStayVisibleAfterScrollingLongContentAndUndo() {
        let app = app()
        let question = Array(repeating: "Explain why the correct answer follows from the evidence.", count: 4).joined(separator: " ")
        let answer = Array(repeating: "The explanation includes several distinct steps and supporting examples.", count: 6).joined(separator: " ")
        create(app, question: question, answer: answer)
        app.tabBars.buttons["ホーム"].tap()
        app.buttons["startRecommended"].tap()
        let reveal = app.buttons["revealAnswer"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 5))
        XCTAssertTrue(reveal.isHittable)
        for _ in 0..<3 { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(reveal.isHittable, "Revealing must never require a scroll to the bottom")
        reveal.tap()
        let again = app.buttons["grade-1"]
        let easy = app.buttons["grade-4"]
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertTrue(easy.isHittable)
        XCTAssertGreaterThanOrEqual(easy.frame.height, 44)
        for _ in 0..<3 { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(again.isHittable)
        XCTAssertTrue(easy.isHittable, "FSRS ratings must stay accessible during content scrolling")
        XCTAssertTrue(app.staticTexts["modelAnswer"].exists)
        attach(app, "Issue54-fixed-review-buttons")
        easy.tap()
        app.buttons["undoReview"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["revealAnswer"].isHittable)
    }

    func testReviewGradesUseTwoRowsForAccessibilityType() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-accessibility"]
        app.launch()
        create(app, question: "Accessibility question", answer: "Accessibility answer")
        app.tabBars.buttons["ホーム"].tap()
        app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.buttons["revealAnswer"].waitForExistence(timeout: 5))
        app.buttons["revealAnswer"].tap()

        let again = app.buttons["grade-1"]
        let hard = app.buttons["grade-2"]
        let good = app.buttons["grade-3"]
        let easy = app.buttons["grade-4"]
        XCTAssertTrue(easy.waitForExistence(timeout: 5))
        for button in [again, hard, good, easy] {
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        XCTAssertLessThan(abs(again.frame.height - hard.frame.height), 8, "Grade names should fit without breaking a word across lines")
        XCTAssertLessThan(abs(again.frame.midY - hard.frame.midY), 8)
        XCTAssertLessThan(abs(good.frame.midY - easy.frame.midY), 8)
        XCTAssertGreaterThan(good.frame.midY, again.frame.midY + 20)
        XCTAssertTrue(again.label.contains("もう一度"))
        XCTAssertTrue(easy.label.contains("簡単だった"))
        attach(app, "Issue54-accessibility-two-column-ratings")
    }

    func testReviewRevealIsAccessibleWhileTypingKeyboardIsVisible() {
        let app = app()
        create(app, question: "Keyboard review question", answer: "Keyboard review answer")
        app.tabBars.buttons["ホーム"].tap()
        app.buttons["startRecommended"].tap()
        app.segmentedControls.buttons["文字入力"].tap()
        let draft = app.descendants(matching: .any)["typedAnswer"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        draft.tap()
        draft.typeText("My typed response")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let reveal = app.buttons["revealAnswer"]
        XCTAssertTrue(reveal.isHittable, "Reveal must remain accessible above the keyboard")
        reveal.tap()
        XCTAssertTrue(app.buttons["grade-3"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["grade-3"].isHittable)
        let keyboardGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [keyboardGone], timeout: 5), .completed, "Keyboard should dismiss when the answer is revealed")
        app.buttons["grade-3"].tap()
    }
}

extension StudyUITests {
    func testOptionalTypedAnswerHistorySettingsSnapshotRestartAndUndo() {
        let app = app()
        create(app, question: "History question", answer: "Stored model answer")
        create(app, question: "Next history question", answer: "Next model answer")
        app.tabBars.buttons["設定"].tap()
        app.buttons["openBackup"].tap()
        let setting = app.buttons["typedAnswerSettings"]
        scrollTo(setting, app: app); setting.tap()
        let toggle = app.switches["typedAnswerSaveToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5)); XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["閉じる"].tap()
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        app.segmentedControls.buttons["文字入力"].tap()
        let input = app.descendants(matching: .any)["typedAnswer"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("Private answer")
        if app.buttons["完了"].exists { app.buttons["完了"].tap() }
        app.buttons["revealAnswer"].tap(); app.buttons["grade-3"].tap(); app.buttons["pauseStudy"].tap()
        app.tabBars.buttons["記録"].tap(); app.buttons["typedAnswerHistory"].tap()
        XCTAssertTrue(app.staticTexts["Private answer"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Stored model answer"].exists)
        attach(app, "Issue10-saved-typed-answer")
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["記録"].waitForExistence(timeout: 15)); app.tabBars.buttons["記録"].tap()
        app.buttons["typedAnswerHistory"].tap()
        XCTAssertTrue(app.staticTexts["Private answer"].waitForExistence(timeout: 10))
        app.tabBars.buttons["ホーム"].tap(); app.buttons["resumeStudy"].tap(); app.buttons["undoReview"].tap(); app.buttons["pauseStudy"].tap()
        app.tabBars.buttons["記録"].tap()
        if app.buttons["typedAnswerHistory"].exists { app.buttons["typedAnswerHistory"].tap() }
        XCTAssertTrue(app.descendants(matching: .any)["typedAnswerHistoryEmpty"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Private answer"].exists)
    }

    func testNoteCardCountsReversePreviewJapaneseStateSearchAndDelete() {
        let app = app()
        create(app, question: "Counts question", answer: "Counts answer")
        let total = app.staticTexts["libraryTotalCounts"]
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        XCTAssertTrue(total.label.contains("1ノート / 1枚"))
        app.staticTexts["Counts question"].firstMatch.tap()
        app.buttons["editNote"].tap()
        let reverse = app.switches["裏表反転カードも作る"]
        scrollTo(reverse, app: app)
        reverse.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let preview = app.buttons["previewNote"]
        for _ in 0..<8 {
            if preview.exists && preview.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(preview.exists && preview.isHittable)
        XCTAssertEqual(app.staticTexts["generatedCardCount"].label, "このノートから2枚の学習カードを作成")
        preview.tap()
        XCTAssertEqual(app.staticTexts["previewCardCount"].label, "このノートから2枚の学習カードを作成")
        attach(app, "Issue38-generated-count-preview")
        app.buttons["closePreview"].tap()
        app.buttons["saveNote"].tap()
        let state = app.descendants(matching: .any)["noteState"]
        scrollTo(state, app: app)
        XCTAssertTrue(app.staticTexts["未学習"].exists || state.label.contains("未学習") || (state.value as? String ?? "").contains("未学習"))
        let suspension = app.switches["学習を一時停止"]
        scrollTo(suspension, app: app)
        suspension.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["noteAvailability"].label.contains("停止中"))
        attach(app, "Issue38-Japanese-state-and-suspension")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        scrollTo(total, app: app)
        XCTAssertTrue(total.label.contains("1ノート / 2枚"))
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("Counts question")
        XCTAssertTrue(app.staticTexts["libraryFilteredCounts"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["libraryFilteredCounts"].label.contains("1ノート / 2枚"))
        if app.buttons["キャンセル"].exists { app.buttons["キャンセル"].tap() }
        app.staticTexts["Counts question"].firstMatch.tap()
        let delete = app.buttons["カードを削除"]
        scrollTo(delete, app: app)
        delete.tap()
        app.buttons["削除"].firstMatch.tap()
        scrollTo(total, app: app)
        XCTAssertTrue(total.label.contains("0ノート / 0枚"))
    }
}
