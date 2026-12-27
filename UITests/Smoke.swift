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
        let login = app.buttons["Продолжить с ChatGPT"]
        XCTAssertTrue(login.waitForExistence(timeout: 4))
        let models = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Модели")).firstMatch
        XCTAssertTrue(models.exists)
        models.tap()
        XCTAssertTrue(app.staticTexts["Whisper Large V3 Turbo"].waitForExistence(timeout: 4))
        capture("Модели")
        app.buttons["Назад"].tap()
        app.swipeUp()
        capture("Подключение ChatGPT")
        app.buttons["Записи"].tap()
        XCTAssertTrue(app.buttons["Импортировать аудио"].waitForExistence(timeout: 4))
        app.buttons["Начать запись"].tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let requested = system.alerts.firstMatch.waitForExistence(timeout: 8)
        XCTAssertFalse(app.buttons["Участники согласны"].exists)
        XCTAssertFalse(app.alerts["Согласие на запись"].exists)
        XCTAssertTrue(requested || app.alerts.firstMatch.exists || app.buttons["Готово"].exists)
        app.terminate()
    }

    #if targetEnvironment(simulator)
        @MainActor func testTabsOnSyntheticMemo() {
            let app = XCUIApplication()
            app.launchArguments = ["--sled-ui-example"]
            app.launch()
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "План выставки"))
                .firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 12))
            capture("Архив")
            row.tap()
            XCTAssertTrue(app.staticTexts["Коротко"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Оставить малый зал."].exists)
            XCTAssertFalse(app.buttons["Повторить анализ на iPhone"].exists)
            capture("Итоги")
            app.buttons["Решения"].tap()
            XCTAssertTrue(app.buttons["Оставить малый зал."].waitForExistence(timeout: 4))
            app.buttons["Открытые вопросы"].tap()
            XCTAssertTrue(app.buttons["Кто встретит гостей у входа?"].waitForExistence(timeout: 4))
            capture("Подробности")
            app.buttons["Решения"].tap()
            app.buttons["Открытые вопросы"].tap()
            app.buttons["Обработка"].tap()
            XCTAssertTrue(app.buttons["Повторить анализ на iPhone"].waitForExistence(timeout: 4))
            app.buttons["Обработка"].tap()
            for tab in ["Текст", "Карта", "Задачи"] {
                app.buttons[tab].tap()
                if tab == "Текст" {
                    XCTAssertTrue(
                        app.staticTexts["А кто встретит гостей у входа?"].waitForExistence(timeout: 4))
                }
                if tab == "Карта" {
                    XCTAssertTrue(app.buttons["Встреча гостей"].waitForExistence(timeout: 4))
                }
                capture(tab)
            }
            let task = app.buttons["task-0"]
            XCTAssertTrue(task.waitForExistence(timeout: 4))
            XCTAssertTrue(task.label.contains("Отправить план"))
            task.tap()
            let checked = app.buttons.matching(NSPredicate(format: "value == %@", "Выполнено")).firstMatch
            XCTAssertTrue(checked.waitForExistence(timeout: 4))
            capture("Задача выполнена")
        }
    #endif

    @MainActor func capture(_ title: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = title
        a.lifetime = .keepAlways
        add(a)
    }
}
