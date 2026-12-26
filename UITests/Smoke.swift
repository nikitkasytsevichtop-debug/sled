import XCTest

final class Smoke: XCTestCase {
    @MainActor func testLaunchAndModels() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["Начать запись"].waitForExistence(timeout: 12))
        capture("Записи")
        app.buttons["Настройки"].tap()
        XCTAssertTrue(app.staticTexts["Обработка"].waitForExistence(timeout: 4))
        capture("Настройки")
        let models = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Модели")).firstMatch
        XCTAssertTrue(models.exists)
        models.tap()
        XCTAssertTrue(app.staticTexts["Whisper Large V3 Turbo"].waitForExistence(timeout: 4))
        capture("Модели")
    }
    @MainActor func capture(_ title: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = title
        a.lifetime = .keepAlways
        add(a)
    }
}
