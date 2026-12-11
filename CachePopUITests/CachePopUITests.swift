//
//  CachePopUITests.swift
//  CachePopUITests
//
//  Created by Vasanth on 13/05/26.
//

import XCTest

final class CachePopUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
