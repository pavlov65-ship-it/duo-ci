import XCTest
final class Look: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    override func setUp() { continueAfterFailure = true }
    func snap(_ n: String, _ app: XCUIApplication) {
        let dir = env["SHOTS"] ?? NSTemporaryDirectory()
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(n).png"))
        try? app.debugDescription.write(toFile: "\(dir)/\(n)-tree.txt", atomically: true, encoding: .utf8)
    }
    func tap(_ app: XCUIApplication, _ label: String, _ wait: TimeInterval = 5) -> Bool {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch
        guard e.waitForExistence(timeout: wait), e.isHittable else { return false }
        e.tap(); sleep(2); return true
    }
    /// Duo: "Save closed and open pictures" ends with the toast
    func test1_saveBoth() throws {
        try XCTSkipUnless(env["DUO"] == "1")
        let app = XCUIApplication(bundleIdentifier: env["APPID"]!)
        app.launchArguments = ["-wall.scene", "bloom", "-wall.livepreview", "1"]
        app.launch()
        XCTAssertTrue(tap(app, "Save closed and open pictures", 20))
        XCTAssertTrue(app.staticTexts["Both pictures saved to Photos"].waitForExistence(timeout: 10))
        snap("saveboth", app)
        app.terminate()
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow"); photos.launch(); sleep(6)
        for _ in 0..<3 { for l in ["Continue", "Not Now"] { _ = tap(photos, l, 2) } }
        snap("saveboth-photos", photos)
    }
    /// Shortcuts: new shortcut, find our action, run it for each state
    func test2_shortcuts() {
        let s = XCUIApplication(bundleIdentifier: "com.apple.shortcuts"); s.launch(); sleep(5)
        for l in ["Continue", "Get Started", "Not Now"] { _ = tap(s, l, 3) }
        snap("sc0", s)
        for l in ["Create Shortcut", "New Shortcut", "Add"] where tap(s, l, 3) { break }
        snap("sc1", s)
        _ = tap(s, "Editor"); sleep(3) // iOS 27 opens on "Describe a shortcut"
        snap("sc1b", s)
        let f = s.searchFields.firstMatch
        if !f.waitForExistence(timeout: 5) { for l in ["Search Actions", "Add Action"] where tap(s, l, 3) { break } }
        if f.waitForExistence(timeout: 5) { f.tap(); f.typeText("Foldframe"); sleep(4) }
        snap("sc2", s)
        let hit = s.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Get Foldframe Wallpaper'")).firstMatch
        if hit.waitForExistence(timeout: 5) { hit.tap(); sleep(3) }
        snap("sc3", s)
        for l in ["Run", "Play", "Run Shortcut"] where tap(s, l, 3) { break }
        sleep(6); snap("sc4", s)
    }
}
