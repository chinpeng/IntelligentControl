import XCTest

@MainActor
final class QuizImportFlowTests: XCTestCase {
    private let app = XCUIApplication()
    private let run = UUID().uuidString

    private func openBank(_ event: String) {
        app.terminate()
        app.launchEnvironment = ["FLOW_RUN": run, "FLOW_EVENT": event]
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        tap("家长入口")
        let pin = app.secureTextFields.firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        pin.tap()
        pin.typeText("246810")
        tap("进入家长页")
        tap("题库和出题规则")
        XCTAssertTrue(app.navigationBars["题库与规则"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '口算、填空和简答'")).firstMatch.exists)
        XCTAssertFalse(app.steppers.matching(NSPredicate(format: "label CONTAINS '单选' OR label CONTAINS '主动回忆'")).firstMatch.exists)
        if !app.buttons["导出 CSV 模板"].exists || !app.buttons["导出 CSV 模板"].isHittable { app.swipeUp() }
    }

    private func tap(_ label: String) {
        let item = app.buttons[label].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Missing \(label): \(app.debugDescription)")
        XCTAssertTrue(item.isEnabled)
        item.tap()
    }

    private func pickFile() {
        let button = app.buttons["从 CSV 导入题库"]
        if !button.exists || !button.isHittable { app.swipeUp(velocity: .slow) }
        tap("从 CSV 导入题库")
        let local = app.cells["DOC.sidebar.item.我的iPad"]
        XCTAssertTrue(local.waitForExistence(timeout: 10), app.debugDescription)
        if !local.isSelected { local.tap() }
        let template = app.cells.matching(NSPredicate(format: "label CONTAINS %@", String(run.prefix(8)))).firstMatch
        XCTAssertTrue(template.waitForExistence(timeout: 8), app.debugDescription)
        print("Picking:", template.label)
        template.tap()
        XCTAssertTrue(app.navigationBars["导入预览"].waitForExistence(timeout: 8), app.debugDescription)
    }

    func testExportPickPreviewAppendRelaunchAndSkipDuplicates() throws {
        // The system Files picker writes outside the host's sandbox.
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "IntelligentControl Import QA")
        continueAfterFailure = false
        openBank("first")
        tap("导出 CSV 模板")
        let filename = app.textFields["DOCPicker.filenameTextField"]
        XCTAssertTrue(filename.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(filename.value as? String, "答题时光题库模板")
        let local = app.cells["DOC.sidebar.item.我的iPad"]
        if !local.isSelected { local.tap() }
        filename.tap()
        filename.typeText(String(run.prefix(8)))
        // The Files save button stays visible with either a hardware or software keyboard.
        tap("DOCPicker.actionButton")
        XCTAssertTrue(filename.waitForNonExistence(timeout: 8), app.debugDescription)
        pickFile()
        XCTAssertTrue(app.staticTexts["一（ ）红花 → 朵"].exists)
        XCTAssertTrue(app.staticTexts["一（ ）小鸟 → 只"].exists)
        XCTAssertTrue(app.staticTexts["提示：想想合适的量词。"].exists)
        tap("取消")
        pickFile()
        XCTAssertTrue(app.staticTexts["有效 3 · 重复 0 · 错误 0"].exists)
        tap("追加并保存 3 组")
        XCTAssertTrue(app.staticTexts["已追加并保存 3 组新题。"].waitForExistence(timeout: 5), app.debugDescription)
        openBank("resume")
        XCTAssertTrue(app.staticTexts["批量导入 · 自编题 3/200 组"].exists)
        pickFile()
        XCTAssertTrue(app.staticTexts["有效 0 · 重复 3 · 错误 0"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["追加并保存 0 组"].exists)
        XCTAssertFalse(app.buttons["追加并保存 0 组"].isEnabled)
        tap("取消")
    }
}
