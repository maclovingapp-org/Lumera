import XCTest

/// End-to-end tests that drive the real app through its accessibility tree.
/// `-LumeraUITesting YES` turns off autosave so killed test runs leave no drafts behind.
final class LumeraUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-LumeraUITesting", "YES"]
    }

    override func tearDown() {
        app.terminate()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func layerRows() -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'layerRow-'"))
    }

    private func replaceText(in field: XCUIElement, with text: String) {
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(text)
    }

    func testFirstLaunchShowsWelcomeWithoutPermissionPrompts() {
        app.launch()
        XCTAssertTrue(element("welcomeView").waitForExistence(timeout: 15), "Welcome window should open at launch")
        XCTAssertTrue(element("templateGrid").exists)
        // Default permissions are none: no system privacy alert may appear at first launch.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter")
        XCTAssertFalse(springboard.dialogs.firstMatch.exists)
        XCTAssertFalse(element("permissionExplainer").exists)
    }

    func testNewDocumentCreatesEditorWithLayers() {
        app.launch()
        XCTAssertTrue(element("welcomeNew").waitForExistence(timeout: 15))
        element("welcomeNew").click()
        XCTAssertTrue(element("newDocumentSheet").waitForExistence(timeout: 5))
        replaceText(in: element("newDocWidth"), with: "800\t")
        replaceText(in: element("newDocHeight"), with: "600\t")
        element("newDocCreate").click()
        XCTAssertTrue(element("canvasArea").waitForExistence(timeout: 10), "An editor window should open")
        XCTAssertTrue(element("layerRow-Background").waitForExistence(timeout: 5))
        XCTAssertTrue(element("layerRow-Layer 1").exists)
    }

    func testNewDocumentValidationRejectsOversizedCanvas() {
        app.launch()
        XCTAssertTrue(element("welcomeNew").waitForExistence(timeout: 15))
        element("welcomeNew").click()
        XCTAssertTrue(element("newDocumentSheet").waitForExistence(timeout: 5))
        replaceText(in: element("newDocWidth"), with: "900000\t")
        XCTAssertTrue(element("newDocValidation").waitForExistence(timeout: 3), "An oversized canvas must show a validation message")
        XCTAssertFalse(element("newDocCreate").isEnabled)
    }

    func testTemplateDeleteLayerAndUndo() {
        app.launch()
        let tile = element("template-poster.aurora")
        XCTAssertTrue(tile.waitForExistence(timeout: 15))
        tile.click()
        XCTAssertTrue(element("canvasArea").waitForExistence(timeout: 10))
        XCTAssertTrue(element("layersList").waitForExistence(timeout: 5) || layerRows().firstMatch.waitForExistence(timeout: 5))
        let before = layerRows().count
        XCTAssertGreaterThan(before, 1)
        layerRows().firstMatch.click()
        element("deleteLayerButton").click()
        let fewer = NSPredicate { _, _ in self.layerRows().count == before - 1 }
        wait(for: [expectation(for: fewer, evaluatedWith: nil)], timeout: 5)
        app.typeKey("z", modifierFlags: .command)
        let restored = NSPredicate { _, _ in self.layerRows().count == before }
        wait(for: [expectation(for: restored, evaluatedWith: nil)], timeout: 5)
    }

    func testSettingsUpdatesShowsVersionWithoutBuildNumber() {
        app.launch()
        XCTAssertTrue(element("welcomeView").waitForExistence(timeout: 15))
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(element("settingsView").waitForExistence(timeout: 5))
        element("settingsPane-updates").click()
        let status = element("updateStatus")
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Check for Updates…"].exists, "Updates must offer a manual check")
        XCTAssertFalse(app.staticTexts["Build"].exists, "A build number must never be shown")
    }

    func testSaveToPhotosShowsExplainerBeforeAnySystemPrompt() {
        app.launch()
        let tile = element("template-poster.aurora")
        XCTAssertTrue(tile.waitForExistence(timeout: 15))
        tile.click()
        XCTAssertTrue(element("canvasArea").waitForExistence(timeout: 10))
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["Save to Photos…"].click()
        XCTAssertTrue(element("permissionExplainer").waitForExistence(timeout: 5), "Lumera must explain the Photos permission before macOS asks")
        element("permissionNotNow").click()
        XCTAssertFalse(element("permissionExplainer").waitForExistence(timeout: 1))
    }
}

/// Launch performance, measured by XCTest on this Mac.
final class LumeraLaunchPerformanceTests: XCTestCase {
    func testLaunchPerformance() {
        let app = XCUIApplication()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-LumeraUITesting", "YES"]
        let options = XCTMeasureOptions(); options.iterationCount = 3
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) {
            app.launch()
            app.terminate()
        }
    }
}
