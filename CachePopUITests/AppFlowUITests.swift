import XCTest

/// Exercises the main product flows against disposable demo data, without confirming removal.
final class AppFlowUITests: XCTestCase {
    @MainActor
    func testCleanupEntrySelectionInLightAndDark() throws {
        continueAfterFailure = false
        for appearance in ["Light", "Dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["-CachePopDemo", "-CachePopAuditUITest", "-ApplePersistenceIgnoreState", "YES"]
            app.launch()
            defer { app.terminate() }
            XCTAssertTrue(app.windows["main"].waitForExistence(timeout: 15))
            app.windows["main"].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).click()
            app.typeKey(",", modifierFlags: .command)
            XCTAssertTrue(app.popUpButtons["Appearance"].waitForExistence(timeout: 5))
            app.popUpButtons["Appearance"].click()
            app.menuItems[appearance].click()
            app.typeKey("1", modifierFlags: .command)
            XCTAssertTrue(app.buttons["Scan My Mac"].waitForExistence(timeout: 5))
            app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
            XCTAssertTrue(app.buttons["Clean…"].waitForExistence(timeout: 45))
            // One row per category. The items and their checkboxes are in its dialog.
            let sheet = app.sheets.firstMatch
            for group in ["xcode", "simulators", "developerCaches", "general", "downloads"] {
                XCTAssertTrue(app.buttons["cleanupGroup.\(group)"].exists, group)
            }
            XCTAssertFalse(app.buttons["cleanupGroup.browsers"].exists)
            XCTAssertFalse(app.buttons["Select Derived data"].exists)
            capture("One row per category \(appearance)", app: app)

            // Xcode, simulator and developer cache items are chosen whole.
            app.buttons["cleanupGroup.xcode"].click()
            let derivedData = sheet.buttons["Select Derived data"]
            XCTAssertTrue(derivedData.waitForExistence(timeout: 5))
            XCTAssertEqual(sheet.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cleanupExpand.'")).count, 0)
            XCTAssertFalse(sheet.textFields["cleanupSearch"].exists, "A short list doesn't need a search field.")
            capture("Xcode dialog \(appearance)", app: app)
            let before = derivedData.value as? String
            derivedData.click()
            XCTAssertNotEqual(derivedData.value as? String, before)
            derivedData.click()
            XCTAssertEqual(derivedData.value as? String, before)
            sheet.buttons["Done"].click()
            XCTAssertTrue(derivedData.waitForNonExistence(timeout: 5))

            app.buttons["cleanupGroup.simulators"].click()
            XCTAssertTrue(sheet.buttons["Done"].waitForExistence(timeout: 5))
            let clones = sheet.buttons.matching(NSPredicate(format: "label == 'Select Clone of iPhone 16'"))
            XCTAssertEqual(clones.count, 3)
            capture("Simulators dialog \(appearance)", app: app)
            sheet.buttons["Done"].click()

            // Other items list their entries under them.
            app.buttons["cleanupGroup.general"].click()
            let trashArrow = sheet.buttons["cleanupExpand.general.trash"]
            XCTAssertTrue(trashArrow.waitForExistence(timeout: 5))
            XCTAssertEqual(trashArrow.value as? String, "Collapsed")
            let archive = sheet.buttons["Select export-final.zip"]
            let recording = sheet.buttons["Select Screen Recording 2026-10-02.mov"]
            XCTAssertFalse(archive.exists)

            // A search finds an entry while its item is closed.
            let search = sheet.textFields["cleanupSearch"]
            search.click()
            search.typeText("export-final")
            XCTAssertTrue(archive.waitForExistence(timeout: 5))
            XCTAssertFalse(recording.exists)
            XCTAssertEqual(archive.value as? String, "Not selected")
            archive.click()
            XCTAssertEqual(archive.value as? String, "Selected")
            search.typeKey("a", modifierFlags: .command)
            search.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
            XCTAssertTrue(sheet.buttons["Select Trash"].waitForExistence(timeout: 5))
            XCTAssertEqual(sheet.buttons["Select Trash"].value as? String, "Partly selected")
            capture("App caches dialog \(appearance)", app: app)

            // The choice is still there after closing and opening the dialog again.
            sheet.buttons["Done"].click()
            XCTAssertTrue(trashArrow.waitForNonExistence(timeout: 5))
            app.buttons["cleanupGroup.general"].click()
            XCTAssertTrue(sheet.buttons["Select Trash"].waitForExistence(timeout: 5))
            XCTAssertEqual(sheet.buttons["Select Trash"].value as? String, "Partly selected")
            sheet.buttons["Done"].click()
            XCTAssertTrue(trashArrow.waitForNonExistence(timeout: 5))

            app.buttons["Clean…"].click()
            XCTAssertTrue(sheet.buttons["Cancel"].waitForExistence(timeout: 5))
            XCTAssertTrue(sheet.staticTexts["Trash"].exists)
            XCTAssertFalse(sheet.staticTexts.matching(NSPredicate(format: "label CONTAINS 'export-final.zip' OR value CONTAINS 'export-final.zip'")).firstMatch.exists)
            capture("Chosen entry confirmation \(appearance)", app: app)
            sheet.buttons["Cancel"].click()
        }
    }

    @MainActor
    func testEveryDownloadHasItsOwnUntickedRow() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-CachePopDemo", "-CachePopAuditUITest", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.windows["main"].waitForExistence(timeout: 15))
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Scan My Mac"].waitForExistence(timeout: 5))
        app.buttons["Scan My Mac"].click()
        XCTAssertTrue(app.buttons["Clean…"].waitForExistence(timeout: 45))

        let category = app.buttons["Select Downloads"]
        XCTAssertEqual(category.value as? String, "Not selected")
        app.buttons["cleanupGroup.downloads"].click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.buttons["Done"].waitForExistence(timeout: 5))

        // Installers are listed with everything else, largest first, and nothing is ticked.
        let names = ["Android SDK backup.zip", "Figma-2026.dmg", "OldTool.pkg"]
        let rows = names.map { sheet.buttons["Select \($0)"] }
        for row in rows {
            XCTAssertTrue(row.exists, row.debugDescription)
            XCTAssertEqual(row.value as? String, "Not selected")
        }
        XCTAssertEqual(rows.map(\.frame.minY), rows.map(\.frame.minY).sorted())
        XCTAssertEqual(sheet.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cleanupExpand.'")).count, 0)
        XCTAssertTrue(sheet.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH 'Modified ' OR value BEGINSWITH 'Modified '")).firstMatch.exists)
        capture("Downloads dialog", app: app)

        // A ticked download is confirmed by name. Nothing is cleaned.
        rows[1].click()
        XCTAssertEqual(rows[1].value as? String, "Selected")
        sheet.buttons["Done"].click()
        XCTAssertTrue(rows[1].waitForNonExistence(timeout: 5))
        XCTAssertEqual(category.value as? String, "Partly selected")
        app.buttons["Clean…"].click()
        XCTAssertTrue(sheet.buttons["Cancel"].waitForExistence(timeout: 5))
        XCTAssertTrue(sheet.staticTexts["Figma-2026.dmg"].exists)
        XCTAssertFalse(sheet.staticTexts["OldTool.pkg"].exists)
        capture("Downloads confirmation", app: app)
        sheet.buttons["Cancel"].click()
    }

    @MainActor
    func testMainSectionsAndReviewFlows() throws {
        for appearance in ["Light", "Dark"] { try verifyMainSections(appearance: appearance) }
    }

    @MainActor
    private func verifyMainSections(appearance: String) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-CachePopDemo", "-CachePopAuditUITest", "-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["LLVM_PROFILE_FILE"] = NSTemporaryDirectory() + "CachePop-audit-ui-%p.profraw"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.windows["main"].waitForExistence(timeout: 15))
        app.windows["main"].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).click()
        let window = app.windows["main"]
        // The smallest window (940 × 720).
        XCTAssertLessThanOrEqual(window.frame.width, 960)
        XCTAssertLessThanOrEqual(window.frame.height, 740)

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.popUpButtons["Appearance"].waitForExistence(timeout: 5))
        app.popUpButtons["Appearance"].click()
        app.menuItems[appearance].click()
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Scan My Mac"].waitForExistence(timeout: 5))
        capture("Clean Up Start \(appearance)", app: app)
        app.typeKey("y", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        capture("History \(appearance)", app: app)
        app.buttons["Done"].click()
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        XCTAssertTrue(app.buttons["Clean…"].waitForExistence(timeout: 45))
        XCTAssertFalse(app.buttons["cleanupGroup.browsers"].exists)
        capture("Compact Clean Up", app: app)
        app.buttons["Clean…"].click()
        XCTAssertTrue(app.sheets.firstMatch.buttons["Cancel"].waitForExistence(timeout: 5))
        capture("Clean Up Confirmation \(appearance)", app: app)
        app.sheets.firstMatch.buttons["Cancel"].click()

        app.typeKey("2", modifierFlags: .command)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Scan My Mac"].waitForExistence(timeout: 5))
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Find Large Files"].waitForExistence(timeout: 5))
        capture("Large Files Start \(appearance)", app: app)
        app.buttons["Find Large Files"].click()
        XCTAssertTrue(app.buttons["Start Over"].waitForExistence(timeout: 30))
        capture("Compact Large Files", app: app)
        // Duplicates is its own section, ⌘9.
        app.typeKey("9", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Find Duplicates"].waitForExistence(timeout: 5))
        app.buttons["Find Duplicates"].click()
        XCTAssertTrue(app.buttons["Start Over"].waitForExistence(timeout: 30))
        capture("Compact duplicate headers \(appearance)", app: app)

        app.typeKey("1", modifierFlags: .command)
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Find Large Files"].waitForExistence(timeout: 5))
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Check Photos"].waitForExistence(timeout: 5))
        capture("Photos Start \(appearance)", app: app)
        app.buttons["Check Photos"].click()
        XCTAssertTrue(app.buttons["Start Over"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Retake'")).firstMatch.exists)
        capture("Compact Photos", app: app)

        app.typeKey("2", modifierFlags: .command)
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Check Photos"].waitForExistence(timeout: 5))
        app.typeKey("4", modifierFlags: .command)
        XCTAssertTrue(app.buttons["monitorDetails"].waitForExistence(timeout: 10))
        capture("Compact System Monitor", app: app)
        app.buttons["monitorDetails"].click()
        XCTAssertTrue(app.buttons["Reset Peaks"].waitForExistence(timeout: 5))
        app.buttons["Done"].click()

        app.typeKey("5", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Measure My Disk"].waitForExistence(timeout: 5))
        app.buttons["Measure My Disk"].click()
        let library = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library'")).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        capture("Compact Disk Usage", app: app)
        library.click()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5))
        app.buttons["Back"].click()

        app.typeKey("4", modifierFlags: .command)
        app.typeKey("5", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Measure My Disk"].waitForExistence(timeout: 5))
        app.typeKey("6", modifierFlags: .command)
        let scanApplications = app.buttons["Scan Applications"]
        XCTAssertTrue(scanApplications.waitForExistence(timeout: 5))
        XCTAssertFalse(scanApplications.waitForNonExistence(timeout: 1), "Opening Applications must wait for an explicit scan.")
        XCTAssertFalse(app.staticTexts["Demo Editor"].firstMatch.exists)
        capture("Applications Start Light", app: app)
        scanApplications.click()
        XCTAssertTrue(app.staticTexts["Demo Editor"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Uninstall…"].exists)
        capture("Compact Applications", app: app)
        app.buttons["Uninstall…"].click()
        XCTAssertTrue(app.buttons["Move to Trash"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].click()

        app.typeKey("1", modifierFlags: .command)
        app.typeKey("6", modifierFlags: .command)
        XCTAssertTrue(scanApplications.waitForExistence(timeout: 5), "Returning to Applications should show its initial screen.")
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Demo Editor"].firstMatch.waitForExistence(timeout: 15))

        app.typeKey("7", modifierFlags: .command)
        let scanLoginItems = app.buttons["Scan Login Items"]
        XCTAssertTrue(scanLoginItems.waitForExistence(timeout: 5))
        XCTAssertFalse(scanLoginItems.waitForNonExistence(timeout: 1), "Opening Login Items must wait for an explicit scan.")
        XCTAssertFalse(app.checkBoxes["Start Dropbox automatically"].exists)
        capture("Login Items Start Light", app: app)
        scanLoginItems.click()
        XCTAssertTrue(app.checkBoxes["Start Dropbox automatically"].waitForExistence(timeout: 10))
        capture("Compact Login Items", app: app)
        XCTAssertEqual(app.buttons.matching(identifier: "Login Items Settings").count, 1)
        app.typeKey("1", modifierFlags: .command)
        app.typeKey("7", modifierFlags: .command)
        XCTAssertTrue(scanLoginItems.waitForExistence(timeout: 5), "Returning to Login Items should show its initial screen.")
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        XCTAssertTrue(app.checkBoxes["Start Dropbox automatically"].waitForExistence(timeout: 10))
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Menu Bar"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Menu Bar"].click()
        for label in ["Show CPU usage", "Show memory usage", "Show drive usage"] {
            let control = app.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@ AND elementType != %d", label, XCUIElement.ElementType.staticText.rawValue
            )).firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 5), "The switch needs an accessible name: \(label)")
            XCTAssertNotNil(control.value)
        }
        for tab in ["Clean Up", "Never Clean", "Large Files", "Menu Bar", "General"] {
            app.buttons[tab].click()
            capture("Settings \(tab) \(appearance)", app: app)
        }
        app.popUpButtons["Appearance"].click()
        app.menuItems["Dark"].click()
        XCTAssertEqual(app.popUpButtons["Appearance"].value as? String, "Dark")
        capture("Compact Settings Dark", app: app)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Scan My Mac"].waitForExistence(timeout: 5), "Navigation should return to the initial screen.")
        app.typeKey("6", modifierFlags: .command)
        XCTAssertTrue(scanApplications.waitForExistence(timeout: 5))
        capture("Applications Start Dark", app: app)
        app.typeKey("7", modifierFlags: .command)
        XCTAssertTrue(scanLoginItems.waitForExistence(timeout: 5))
        capture("Login Items Start Dark", app: app)
    }

    @MainActor
    func testDownloadsThresholdMenuInLightAndDark() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-CachePopDemo", "-CachePopAuditUITest", "-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["LLVM_PROFILE_FILE"] = NSTemporaryDirectory() + "CachePop-threshold-ui-%p.profraw"
        app.launch()
        defer { app.terminate() }
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.popUpButtons["Appearance"].waitForExistence(timeout: 10))
        for appearance in ["Dark", "Light"] {
            app.buttons["General"].click()
            app.popUpButtons["Appearance"].click()
            app.menuItems[appearance].click()
            app.buttons["Clean Up"].click()
            let threshold = app.descendants(matching: .any).matching(identifier: "redownloadThresholdMenu").firstMatch
            XCTAssertTrue(threshold.waitForExistence(timeout: 5))
            threshold.click()
            app.menuItems["Over 250 MB"].click()
            XCTAssertEqual(threshold.value as? String, "Over 250 MB")
            threshold.click()
            app.menuItems["Over 100 MB"].click()
            XCTAssertEqual(threshold.value as? String, "Over 100 MB")
            capture("Blue threshold menu \(appearance)", app: app)
        }
    }

    @MainActor
    private func capture(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.windows["main"].screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
