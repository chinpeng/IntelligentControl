import XCTest

@MainActor
final class FlowTests: XCTestCase {
    private let app = XCUIApplication()
    private let run = UUID().uuidString

    private func launch(_ event: String = "resume", seconds: Int = 0, fail: Bool = false, auth: String = "approved") {
        continueAfterFailure = false
        app.terminate()
        app.launchEnvironment = [
            "FLOW_RUN": run, "FLOW_EVENT": event, "FLOW_TIME": String(seconds),
            "FLOW_FAIL": fail ? "1" : "0", "FLOW_AUTH": auth
        ]
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
    }

    private func text(_ value: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[value].firstMatch.waitForExistence(timeout: 5),
                      "Missing \(value)", file: file, line: line)
    }

    private func tap(_ value: String) {
        let button = app.buttons[value].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing button \(value)")
        XCTAssertTrue(button.isEnabled, "Disabled button \(value)")
        button.tap()
    }

    private func check(_ phase: String, blocked: Bool, releases: Int, registered: Bool = true, scope: String = "AB") {
        let message = "模拟 \(phase) · 屏蔽 \(blocked ? scope : "无") · 解除 \(releases) · 登记 \(registered ? "有效" : "无")"
        text(message)
        print(message)
        if blocked { XCTAssertFalse(app.staticTexts["本轮可以使用"].exists) }
    }

    private func question() throws -> (prompt: String, answer: String) {
        let element = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '÷'")).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        let prompt = element.label
        let operands = prompt.split(separator: " ").compactMap { Int($0) }
        XCTAssertEqual(operands.count, 2)
        let divisor = try XCTUnwrap(operands.last)
        XCTAssertGreaterThan(divisor, 0)
        return (prompt, String(try XCTUnwrap(operands.first) / divisor))
    }

    private func typeAnswer(_ answer: String? = nil) throws {
        let item = try question()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["提交答案"].isEnabled)
        XCTAssertFalse(app.buttons[item.answer].exists)
        field.tap()
        field.typeText(answer ?? item.answer)
        XCTAssertEqual(field.value as? String, answer ?? item.answer)
        let submit = app.buttons["提交答案"]
        XCTAssertTrue(submit.isEnabled && submit.isHittable)
        submit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func parent(scrollToActions: Bool = false) {
        tap("家长入口")
        let field = app.secureTextFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("246810")
        if app.buttons["隐藏键盘"].exists { tap("隐藏键盘") }
        tap("进入家长页")
        XCTAssertTrue(app.navigationBars["家长设置"].waitForExistence(timeout: 5))
        if scrollToActions { app.swipeUp() }
    }

    private func report(thresholds: Int, failures: Int) {
        parent()
        app.swipeUp()
        print("管控核对", app.staticTexts.allElementsBoundByIndex.map(\.label))
        text("管控状态、idle_allowed")
        text("累计阈值回调、\(thresholds) 次")
        text("注册失败、\(failures) 次")
        let reports = app.buttons["答题记录与系统时长"]
        if !reports.exists || !reports.isHittable { app.swipeDown() }
        tap("答题记录与系统时长")
        XCTAssertTrue(app.navigationBars["学习与使用"].waitForExistence(timeout: 5))
        print("学习核对", app.staticTexts.allElementsBoundByIndex.map(\.label))
    }

    func testTwoRoundsWithInterruptedVariantAndFailedRearm() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        launch("first")
        check("quiz_required", blocked: true, releases: 0)
        try typeAnswer()
        text("第 2 / 2 题 · 数学")
        let original = try question()
        try typeAnswer("0")
        text("用乘法口诀反过来验证除法。")

        launch(fail: true)
        check("quiz_required", blocked: true, releases: 0)
        text("用乘法口诀反过来验证除法。")
        XCUIDevice.shared.orientation = .landscapeRight
        tap("继续做变式题")
        text("第 2 / 2 题 · 数学")
        XCTAssertNotEqual(try question().prompt, original.prompt)
        try typeAnswer()
        text("已答对，等待重新计时")
        let error = NSPredicate(format: "label == %@", "未能注册监控，请重试：模拟注册故障")
        XCTAssertEqual(app.staticTexts.matching(error).count, 1)
        check("suspended", blocked: true, releases: 0)
        tap("重试注册")
        check("suspended", blocked: true, releases: 0)

        XCUIDevice.shared.orientation = .portrait
        launch()
        text("已答对，等待重新计时")
        check("suspended", blocked: true, releases: 0)
        tap("重试注册")
        text("本轮可以使用")
        check("idle_allowed", blocked: false, releases: 1)

        launch("threshold")
        check("quiz_required", blocked: true, releases: 1)
        text("第 1 / 2 题 · 数学")
        try typeAnswer()
        text("第 2 / 2 题 · 数学")
        try typeAnswer()
        text("本轮可以使用")
        check("idle_allowed", blocked: false, releases: 2)
        report(thresholds: 2, failures: 2)
        text("首答正确、3 / 4")
        text("答错、1")
        text("提示后掌握、1")
        text("提示 / 变式、1 / 1")
        app.swipeUp()
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '单选'")).firstMatch.exists)
        text("家长跳过 / 豁免、0 / 0")
    }

    func testPickerRejectsUnsupportedSelectionsAndKeepsDraftUntilSaved() async throws {
        XCUIDevice.shared.orientation = .portrait
        launch("first")
        parent()
        tap("勾选应用（已选 2 个）")
        text("应用 2 个 · 分类 0 个 · 网站 0 个")
        tap("模拟应用 A")
        tap("模拟应用 B")
        text("没有选中应用。请展开分类，勾选具体的应用。")
        XCTAssertFalse(app.buttons["完成"].isEnabled)
        tap("模拟分类")
        text("应用 0 个 · 分类 1 个 · 网站 0 个")
        text("请取消整类和网站的勾选，展开分类后逐个选择应用。")
        XCTAssertFalse(app.buttons["完成"].isEnabled)
        tap("模拟分类")
        tap("模拟应用 C")
        tap("模拟网站")
        text("应用 1 个 · 分类 0 个 · 网站 1 个")
        XCTAssertFalse(app.buttons["完成"].isEnabled)
        tap("取消")
        check("quiz_required", blocked: true, releases: 0)

        tap("勾选应用（已选 2 个）")
        tap("模拟应用 A")
        tap("完成")
        text("清单未保存 · 已保存 2 个应用")
        // Cross at least one four-second foreground refresh.
        try await Task.sleep(for: .seconds(5))
        check("quiz_required", blocked: true, releases: 0)
        tap("勾选应用（已选 1 个）")
        tap("模拟应用 C")
        tap("取消")
        tap("勾选应用（已选 1 个）")
        text("应用 1 个 · 分类 0 个 · 网站 0 个")
        tap("完成")
        tap("保存清单与阈值")
        tap("好")
        check("quiz_required", blocked: true, releases: 0, scope: "B")

        launch()
        check("quiz_required", blocked: true, releases: 0, scope: "B")
        parent()
        tap("勾选应用（已选 1 个）")
        tap("清空草稿")
        tap("保存清单与阈值")
        tap("取消")
        check("quiz_required", blocked: true, releases: 0, scope: "B")
        tap("保存清单与阈值")
        tap("清空并停止监控")
        tap("好")
        check("needs_setup", blocked: false, releases: 1, registered: false)
    }

    func testAuthorizationRecoveryRequiresReselectionAndRestoresProgress() throws {
        XCUIDevice.shared.orientation = .portrait
        launch("first")
        try typeAnswer()
        text("第 2 / 2 题 · 数学")
        let pending = try question()
        parent(scrollToActions: true)
        tap("开始一次性豁免")
        check("unrestricted_once", blocked: false, releases: 1)

        launch(seconds: 10, auth: "unknown")
        text("屏幕使用时间未授权")
        check("suspended", blocked: false, releases: 1)
        launch(seconds: 20)
        check("unrestricted_once", blocked: false, releases: 1)
        launch(seconds: 30, auth: "denied")
        text("屏幕使用时间未授权")
        check("suspended", blocked: false, releases: 1, registered: false)

        launch(seconds: 40)
        text("还未勾选应用")
        check("needs_setup", blocked: false, releases: 1, registered: false)
        parent()
        tap("勾选应用（已选 0 个）")
        tap("模拟应用 C")
        tap("完成")
        tap("保存清单与阈值")
        tap("好")
        tap("锁定并退出")
        check("quiz_required", blocked: true, releases: 1, scope: "C")
        launch(seconds: 901)
        check("quiz_required", blocked: true, releases: 1, scope: "C")
        text("第 2 / 2 题 · 数学")
        text(pending.prompt)
        try typeAnswer()
        check("idle_allowed", blocked: false, releases: 2)
        report(thresholds: 1, failures: 0)
        text("首答正确、2 / 2")
        app.swipeUp()
        text("家长跳过 / 豁免、0 / 1")
    }

    func testExemptionExpiryAndFailedParentPassDoNotDiscardPendingQuiz() throws {
        XCUIDevice.shared.orientation = .portrait
        launch("first")
        check("quiz_required", blocked: true, releases: 0)
        let pending = try question().prompt
        parent(scrollToActions: true)
        tap("开始一次性豁免")
        text("家长已临时放行")
        check("unrestricted_once", blocked: false, releases: 1)
        launch(seconds: 899)
        text("家长已临时放行")
        check("unrestricted_once", blocked: false, releases: 1)
        launch(seconds: 900, fail: true)
        text("监控暂不可用")
        check("suspended", blocked: true, releases: 1, registered: false)
        launch(seconds: 900)
        tap("重试注册")
        text(pending)
        check("quiz_required", blocked: true, releases: 1)

        launch(seconds: 901, fail: true)
        parent(scrollToActions: true)
        tap("跳过本轮答题并重新计时")
        text("未能注册监控，请重试：模拟注册故障")
        tap("好")
        tap("锁定并退出")
        check("suspended", blocked: true, releases: 1)
        launch(seconds: 902)
        tap("重试注册")
        text(pending)
        check("quiz_required", blocked: true, releases: 1)
        parent(scrollToActions: true)
        tap("跳过本轮答题并重新计时")
        text("本轮可以使用")
        check("idle_allowed", blocked: false, releases: 2)
        report(thresholds: 1, failures: 2)
        text("首答正确、0 / 0")
        app.swipeUp()
        text("家长跳过 / 豁免、1 / 1")
    }
}
