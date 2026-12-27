import XCTest
final class Probe: XCTestCase {
    let dir = ProcessInfo.processInfo.environment["SHOTS"] ?? NSTemporaryDirectory()
    let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    override func setUp() { continueAfterFailure = true }
    func snap(_ n: String, _ app: XCUIApplication? = nil) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(n).png"))
        if let app { try? app.debugDescription.write(toFile: "\(dir)/\(n)-tree.txt", atomically: true, encoding: .utf8) }
    }
    func tapFirst(_ app: XCUIApplication, _ labels: [String]) -> Bool {
        for l in labels {
            let e = app.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@", l)).firstMatch
            if e.waitForExistence(timeout: 3), e.isHittable { e.tap(); sleep(2); return true }
        }
        return false
    }
    func test1_photosShare() {
        let app = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        app.launch(); sleep(6)
        for _ in 0..<4 where tapFirst(app, ["Continue", "Not Now", "Get Started"]) {}
        snap("p0-grid", app)
        for (k, n) in ["control", "basic"].enumerated() {   // newest first: the camera pair was added last
            let cells = app.images.matching(NSPredicate(format: "label CONTAINS[c] 'Photo'"))
            let i = cells.count - 1 - k
            guard i >= 0 else { snap("p1-\(n)-none", app); continue }
            cells.element(boundBy: i).tap(); sleep(3)
            snap("p1-\(n)-open", app)
            _ = tapFirst(app, ["Share"]); sleep(3)
            snap("p2-\(n)-share", app)
            app.swipeUp(); sleep(2)
            snap("p3-\(n)-share-more", app)
            if tapFirst(app, ["Use as Wallpaper"]) { sleep(6); snap("p4-\(n)-wall", sb); snap("p4b-\(n)-wall", app) }
            app.terminate(); app.launch(); sleep(5)
        }
    }
    func test2_settings() {
        let app = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        app.launch(); sleep(4); snap("s0", app); app.swipeUp(); sleep(1); snap("s1", app)
        if tapFirst(app, ["Wallpaper"]) { sleep(4); snap("s2-wallpaper", app) }
    }
    func test3_lockScreen() {
        XCUIDevice.shared.press(.home); sleep(2)
        let lock = NSSelectorFromString("pressLockButton")
        guard XCUIDevice.shared.responds(to: lock) else { return }
        XCUIDevice.shared.perform(lock); sleep(2); XCUIDevice.shared.perform(lock); sleep(3)
        snap("l0-lock", sb)
        sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).press(forDuration: 2.5); sleep(4)
        snap("l1-longpress", sb)
        if tapFirst(sb, ["Add New", "Add", "Customize", "Customise"]) { sleep(3); snap("l2-add", sb) }
    }
}
