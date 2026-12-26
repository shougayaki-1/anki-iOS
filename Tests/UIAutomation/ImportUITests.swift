import XCTest

final class ImportUITests: XCTestCase {
    func testCSV3000ProgressAndSavedCount() {
        csv3000Import(rapidConfirmation: false)
    }

    func testCSV3000RapidConfirmationPersistsOnce() {
        csv3000Import(rapidConfirmation: true)
    }

    private func csv3000Import(rapidConfirmation: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString, "-study-test-import-3000"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["ライブラリ"].waitForExistence(timeout: 15))
        app.tabBars.buttons["ライブラリ"].tap(); app.buttons["libraryActions"].tap(); app.buttons["openImport"].tap()
        let preview = app.buttons["previewImport"]
        for _ in 0..<8 where !preview.isHittable { app.swipeUp() }
        preview.tap()
        XCTAssertTrue(app.buttons["confirmImport"].waitForExistence(timeout: 10))
        app.buttons["confirmImport"].tap()
        let commit = app.buttons["commitImport"].firstMatch
        if rapidConfirmation { commit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap() }
        else { commit.tap() }
        let result = app.staticTexts["importResult"]
        if !rapidConfirmation {
            XCTAssertTrue(result.waitForExistence(timeout: 20))
            XCTAssertTrue(result.label.contains("処理 3000行"))
            XCTAssertTrue(result.label.contains("新規 3000ノート"))
            XCTAssertTrue(result.label.contains("新規カード 3000枚"))
            XCTAssertFalse(app.otherElements["importProcessingOverlay"].exists)
            app.buttons["closeImport"].tap()
        } else {
            // The second coordinate tap may land on the completion's Close button
            // after a fast commit. Check persisted counts whichever screen remains.
            let finished = NSPredicate { _, _ in result.exists || app.buttons["libraryActions"].exists }
            expectation(for: finished, evaluatedWith: app)
            waitForExpectations(timeout: 20)
            if result.exists { app.buttons["closeImport"].tap() }
        }
        let deck = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'libraryDeck-' AND label CONTAINS 'マイデッキ'")).firstMatch
        XCTAssertTrue(deck.waitForExistence(timeout: 10))
        XCTAssertTrue(deck.label.contains("配下3,000枚"))
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["ライブラリ"].waitForExistence(timeout: 15))
        app.tabBars.buttons["ライブラリ"].tap()
        XCTAssertTrue(deck.waitForExistence(timeout: 10))
        XCTAssertTrue(deck.label.contains("配下3,000枚"), "再起動後も一度だけ保存されている")
    }
    func testImportCompletionInspectContinueAndRetryZero() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["ライブラリ"].waitForExistence(timeout: 15))
        app.tabBars.buttons["ライブラリ"].tap(); app.buttons["libraryActions"].tap(); app.buttons["openImport"].tap()
        func importOne() {
            let text = app.textViews["importText"]
            XCTAssertTrue(text.waitForExistence(timeout: 5)); text.tap()
            text.typeText("Q: Completion card\nA: Completion answer")
            app.buttons["完了"].tap()
            app.buttons["previewImport"].tap()
            app.buttons["confirmImport"].tap(); app.buttons["commitImport"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["importResult"].waitForExistence(timeout: 10))
        }
        func tapVisible(_ id: String) {
            let button = app.buttons[id]
            for _ in 0..<5 where !button.isHittable { app.swipeUp() }
            button.tap()
        }
        importOne()
        XCTAssertEqual(app.staticTexts["importCompletionTitle"].label, "取り込みが完了しました")
        tapVisible("viewImportedCards")
        XCTAssertTrue(app.staticTexts["Completion card"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tapVisible("continueImport")
        XCTAssertTrue(app.textViews["importText"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews["importText"].value as? String, "")
        importOne()
        XCTAssertEqual(app.staticTexts["importCompletionTitle"].label, "追加・更新はありません")
        XCTAssertFalse(app.buttons["viewImportedCards"].exists)
        tapVisible("retryEmptyImport")
        XCTAssertTrue(app.buttons["confirmImport"].waitForExistence(timeout: 5))
        app.buttons["closeImport"].tap()
        XCTAssertTrue(app.buttons["libraryActions"].waitForExistence(timeout: 5))
    }

    func testCSVHintHeaderPreviewEditingAndLearning() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["ライブラリ"].waitForExistence(timeout: 15))
        app.tabBars.buttons["ライブラリ"].tap(); app.buttons["libraryActions"].tap(); app.buttons["openImport"].tap()
        let text = app.textViews["importText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5)); text.tap()
        text.typeText("question,answer,ヒント\nCSV hint question,CSV answer,Initial clue")
        app.buttons["完了"].tap()
        app.descendants(matching: .any)["importFormat"].tap(); app.buttons["CSV（カンマ）"].tap()
        let preview = app.buttons["previewImport"]
        for _ in 0..<8 where !preview.isHittable { app.swipeUp() }
        preview.tap()
        let hint = app.descendants(matching: .any)["importHint-2"]
        for _ in 0..<8 where !hint.exists || !hint.isHittable { app.swipeUp() }
        XCTAssertEqual(hint.value as? String, "Initial clue")
        hint.tap(); hint.typeText(" edited")
        let editedHint = hint.value as? String ?? ""
        XCTAssertTrue(editedHint.contains("edited"))
        app.buttons["完了"].tap()
        app.buttons["confirmImport"].tap(); app.buttons["commitImport"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["importResult"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["importResult"].label.contains("新規 1ノート"))
        app.buttons["closeImport"].tap()
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.buttons["toggleHint"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["studyHint"].exists)
        app.buttons["toggleHint"].tap()
        XCTAssertEqual(app.staticTexts["studyHint"].label, editedHint)
        XCTAssertFalse(app.staticTexts["modelAnswer"].exists)
    }
    func testPastePreviewConfirmDuplicatesAndErrorsThenLearn() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString]
        app.launch()
        let library = app.tabBars.buttons["ライブラリ"]
        XCTAssertTrue(library.waitForExistence(timeout: 15)); library.tap()
        app.buttons["libraryActions"].tap(); app.buttons["openImport"].tap()
        let text = app.textViews["importText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5)); text.tap()
        text.typeText("Q: Import first\nA: First answer\nQ: Import first\nA: First answer\nQ: Import second\nA: Second answer\nQ: Incomplete")
        app.buttons["完了"].tap()
        app.buttons["previewImport"].tap()
        let confirm = app.buttons["confirmImport"]
        for _ in 0..<8 where !confirm.isHittable { app.swipeUp() }
        XCTAssertTrue(confirm.exists); confirm.tap()
        app.buttons["確定して保存"].firstMatch.tap()
        let result = app.staticTexts["importResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertTrue(result.label.contains("処理 2行 / 重複スキップ 1行 / 除外 0行 / エラー 1行"))
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = "Phase2-import-results"
        image.lifetime = .keepAlways; add(image)
        app.buttons["閉じる"].tap()
        let deck = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'libraryDeck-' AND label CONTAINS 'マイデッキ'")).firstMatch
        XCTAssertTrue(deck.waitForExistence(timeout: 5))
        if deck.value as? String == "折り畳み中" { deck.tap() }
        XCTAssertTrue(app.staticTexts["Import first"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Import second"].exists)
        app.tabBars.buttons["ホーム"].tap(); app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.staticTexts["reviewQuestion"].waitForExistence(timeout: 5))
        app.buttons["revealAnswer"].tap(); app.buttons["grade-3"].tap()
        XCTAssertTrue(app.staticTexts["reviewQuestion"].waitForExistence(timeout: 5))
        app.buttons["pauseStudy"].tap()
    }
    func testLargeCSVCanConfirmWithoutScrollingThroughRows() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString]
        app.launch()
        let library = app.tabBars.buttons["ライブラリ"]
        XCTAssertTrue(library.waitForExistence(timeout: 15)); library.tap()
        app.buttons["libraryActions"].tap(); app.buttons["openImport"].tap()
        let text = app.textViews["importText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5)); text.tap()
        let csv = "Question,Answer\n" + (1...41).map { "Q\($0),A\($0)" }.joined(separator: "\n")
        text.typeText(csv)
        app.buttons["完了"].tap()
        let format = app.descendants(matching: .any)["importFormat"]
        for _ in 0..<4 where !format.isHittable { app.swipeUp() }
        XCTAssertTrue(format.exists); format.tap()
        app.buttons["CSV（カンマ）"].tap()
        let preview = app.buttons["previewImport"]
        for _ in 0..<4 where !preview.isHittable { app.swipeUp() }
        XCTAssertTrue(preview.isHittable); preview.tap()
        let confirm = app.buttons["confirmImport"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(confirm.isHittable, "大量の行をスクロールしなくても確定できる")
        XCTAssertGreaterThanOrEqual(confirm.frame.height, 48)
        let previewImage = XCTAttachment(screenshot: app.screenshot())
        previewImage.name = "Large-CSV-pinned-confirm"; previewImage.lifetime = .keepAlways; add(previewImage)
        let summary = app.staticTexts["importPageSummary"]
        func reachPageControls() {
            for _ in 0..<40 {
                let next = app.buttons["nextImportPage"]
                let top = app.navigationBars.firstMatch.frame.maxY + 8
                let bottom = confirm.frame.minY - 8
                if next.exists && next.isHittable && next.frame.minY >= top && next.frame.maxY <= bottom { return }
                let above = next.exists && next.frame.minY < top
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: above ? 0.35 : 0.65))
                    .press(forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: above ? 0.6 : 0.4)))
            }
            XCTFail("Page controls must be inside the unobscured preview")
        }
        reachPageControls()
        XCTAssertTrue(summary.label.contains("1〜20 / 41行"))
        app.buttons["nextImportPage"].tap()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "21〜40 / 41行"), evaluatedWith: summary)
        waitForExpectations(timeout: 5)
        reachPageControls()
        app.buttons["nextImportPage"].tap()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "41〜41 / 41行"), evaluatedWith: summary)
        waitForExpectations(timeout: 5)
        reachPageControls()
        app.buttons["previousImportPage"].tap()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "21〜40 / 41行"), evaluatedWith: summary)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(confirm.isHittable); confirm.tap()
        app.buttons["確定して保存"].firstMatch.tap()
        let result = app.staticTexts["importResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertTrue(result.label.contains("処理 41行 / 重複スキップ 0行 / 除外 0行 / エラー 0行"))
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Large-CSV-import-result"; image.lifetime = .keepAlways; add(image)
    }

    func testHierarchyCreationAndParentScopeStudy() {
        let app = XCUIApplication()
        app.launchArguments = ["-study-test-store", UUID().uuidString]
        app.launch()
        let library = app.tabBars.buttons["ライブラリ"]
        XCTAssertTrue(library.waitForExistence(timeout: 15)); library.tap()
        app.buttons["libraryActions"].tap(); app.buttons["createLibraryDeck"].tap()
        let name = app.textFields["deckNameInput"]
        XCTAssertTrue(name.waitForExistence(timeout: 5)); name.tap(); name.typeText("Science")
        app.buttons["保存"].tap()
        app.buttons["libraryActions"].tap(); app.buttons["createLibraryDeck"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5)); name.tap(); name.typeText("Biology")
        app.buttons["deckParentPicker"].tap(); app.buttons["Science"].firstMatch.tap()
        app.buttons["保存"].tap()
        let expand = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'libraryDeck-' AND label CONTAINS 'Science'")).firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        expand.tap()
        let child = app.buttons["Biologyの操作"]
        XCTAssertTrue(child.waitForExistence(timeout: 5))
        app.buttons["addNote"].tap()
        app.buttons["noteDeckPicker"].tap()
        app.buttons["Scienceを展開する"].tap()
        app.buttons["Science / Biology"].firstMatch.tap()
        let q = app.descendants(matching: .any)["questionInput"]
        for _ in 0..<8 where !q.exists || !q.isHittable { app.swipeUp() }
        XCTAssertTrue(q.waitForExistence(timeout: 5))
        q.tap(); q.typeText("Cell question")
        let a = app.descendants(matching: .any)["answerInput"]
        for _ in 0..<8 where !a.exists || !a.isHittable { app.swipeUp() }
        a.tap(); a.typeText("Cell answer")
        app.buttons["saveNote"].tap()
        app.tabBars.buttons["ホーム"].tap()
        app.buttons["openStudyFilter"].tap()
        app.buttons["studyDeckPicker"].tap(); app.buttons["Science"].firstMatch.tap()
        app.buttons["applyStudyFilter"].tap()
        app.buttons["startRecommended"].tap()
        XCTAssertTrue(app.staticTexts["reviewQuestion"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["reviewQuestion"].label, "Cell question")
        app.buttons["pauseStudy"].tap()
    }

}

extension ImportUITests {
    func testDeckUpdateDiffConsentKeepAndReset() throws {
        let app = XCUIApplication(), id = UUID().uuidString
        func scrollTo(_ element: XCUIElement) throws {
            for _ in 0..<22 {
                let top = app.navigationBars.firstMatch.frame.maxY + 8
                let confirm = app.buttons["confirmDeckImport"]
                let bottom = confirm.exists ? confirm.frame.minY - 8 : app.frame.maxY - 70
                if element.exists && element.isHittable && element.frame.minY >= top && element.frame.maxY <= bottom { return }
                let down = element.exists && element.frame.minY < top
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: down ? 0.3 : 0.7)).press(forDuration: 0.01,
                    thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: down ? 0.7 : 0.3)))
            }
            XCTFail("対象の操作が表示されません")
            throw NSError(domain: "DeckUpdateUI", code: 1)
        }
        func attach(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
        }
        for reset in [false, true] {
            app.launchArguments = ["-study-test-store", id, "-study-test-deck-update"] + (reset ? ["-study-test-deck-update-reset"] : [])
            app.launch()
            XCTAssertTrue(app.tabBars.buttons["ライブラリ"].waitForExistence(timeout: 15))
            app.tabBars.buttons["ライブラリ"].tap(); app.buttons["libraryActions"].tap(); app.buttons["openImport"].tap()
            XCTAssertTrue(app.buttons["confirmDeckImport"].waitForExistence(timeout: 10))
            let mode = app.descendants(matching: .any)["deckImportMode"].firstMatch
            try scrollTo(mode); mode.tap(); app.buttons["選択した既存デッキに統合"].tap()
            let diff = app.buttons["更新差分を確認"].firstMatch
            try scrollTo(diff); diff.tap()
            let consent = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'deckUpdateConsent-'")).firstMatch
            try scrollTo(consent)
            XCTAssertEqual(consent.value as? String, "0")
            XCTAssertFalse(app.buttons["confirmDeckImport"].isEnabled)
            attach(reset ? "Issue106-reset-diff-before-consent" : "Issue106-preserve-diff-before-consent")
            consent.switches.firstMatch.tap()
            XCTAssertEqual(consent.value as? String, "1")
            XCTAssertTrue(app.buttons["confirmDeckImport"].isEnabled)
            // Cancellation leaves consent and data unchanged, then explicit confirmation commits.
            app.buttons["confirmDeckImport"].tap()
            XCTAssertTrue(app.buttons["commitDeckImport"].firstMatch.waitForExistence(timeout: 5))
            let dismissRegion = app.otherElements["PopoverDismissRegion"]
            if dismissRegion.exists { dismissRegion.tap() }
            else { app.buttons["キャンセル"].firstMatch.tap() }
            XCTAssertTrue(app.buttons["confirmDeckImport"].exists)
            app.buttons["confirmDeckImport"].tap()
            XCTAssertTrue(app.buttons["commitDeckImport"].firstMatch.waitForExistence(timeout: 5))
            app.buttons["commitDeckImport"].firstMatch.tap()
            let result = app.staticTexts["deckExchangeResult"]
            XCTAssertTrue(result.waitForExistence(timeout: 20))
            XCTAssertTrue(result.label.contains("更新 1ノート"))
            XCTAssertTrue(result.label.contains("未学習リセット \(reset ? 1 : 0)"))
            attach(reset ? "Issue106-reset-result" : "Issue106-preserve-result")
            app.terminate()
        }
    }
}
