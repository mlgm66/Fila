import XCTest

@MainActor
final class KeyboardPasteTests: XCTestCase {
    /// 模拟器首次接入测试键盘时，系统可能接收首个快捷键。用刷新建立焦点，粘贴只发一次。
    func testPasteAfterRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.mlgm.fila")
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        let target = app.staticTexts["PasteTarget"].firstMatch
        let clipboard = app.buttons["Clipboard"].firstMatch
        let replace = app.buttons["Replace"].firstMatch

        for (source, action, canMerge) in [("Move.txt", "Move", false), ("PasteFolder", "Copy", true)] {
            app.launch()
            XCTAssertTrue(target.waitForExistence(timeout: 8))
            XCTAssertFalse(clipboard.exists)
            app.buttons["More"].firstMatch.tap()
            app.buttons["Select"].firstMatch.tap()
            app.staticTexts[source].firstMatch.tap()
            app.buttons[action].firstMatch.tap()
            target.tap()
            XCTAssertTrue(app.staticTexts["Destination.txt"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(clipboard.exists)

            app.typeKey("r", modifierFlags: .command)
            app.typeKey("v", modifierFlags: .command)
            XCTAssertTrue(replace.waitForExistence(timeout: 5))
            XCTAssertEqual(app.buttons["Merge"].firstMatch.exists, canMerge)
            app.buttons["Cancel"].firstMatch.tap()
            XCTAssertTrue(replace.waitForNonExistence(timeout: 5))
            XCTAssertTrue(clipboard.exists)
            app.buttons["Back"].firstMatch.tap()
            XCTAssertTrue(target.waitForExistence(timeout: 5))
        }
    }
}
