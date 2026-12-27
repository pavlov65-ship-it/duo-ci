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
    /// every Live Photo of the library: Share > Use as Wallpaper, wait for the editor, then its "More" menu
    func test1_photosShare() {
        let app = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        app.launch(); sleep(6)
        for _ in 0..<4 where tapFirst(app, ["Continue", "Not Now", "Get Started"]) {}
        let live = NSPredicate(format: "label BEGINSWITH[c] 'Live Photo,'")
        let n = app.images.matching(live).count
        snap("p0-grid-\(n)", app)
        for i in 0..<min(n, 5) {
            let cell = app.images.matching(live).element(boundBy: i)
            guard cell.waitForExistence(timeout: 10) else { continue }
            try? cell.label.write(toFile: "\(dir)/w\(i)-label.txt", atomically: true, encoding: .utf8)
            cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap(); sleep(3)
            snap("w\(i)-a-open")
            guard tapFirst(app, ["Share"]) else { snap("w\(i)-noshare", app); app.terminate(); app.launch(); sleep(6); continue }
            sleep(3); app.swipeUp(); sleep(2)
            guard tapFirst(app, ["Use as Wallpaper"]) else { snap("w\(i)-nowall", app); app.terminate(); app.launch(); sleep(6); continue }
            var t = 0
            sleep(5)
            while t < 100, app.staticTexts["Preparing"].exists || sb.staticTexts["Preparing"].exists { sleep(5); t += 5 }
            sleep(10)
            snap("w\(i)-b-editor-\(t)", app)
            let more = app.buttons.matching(NSPredicate(format: "label == 'More'")).allElementsBoundByIndex.last { $0.isHittable }
            if let more { more.tap(); sleep(3); snap("w\(i)-c-more", app); app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45)).tap(); sleep(2) }
            _ = tapFirst(app, ["Cancel"]); sleep(2)
            app.terminate(); sleep(2); app.launch(); sleep(6)
        }
    }
    /// The cover sheet (pulled from the top edge) shows the Lock Screen's clock and wallpaper: closed and open Duo
    func test4_coverSheet() {
        let tag = ProcessInfo.processInfo.environment["POSE"] ?? "x"
        XCUIDevice.shared.press(.home); sleep(2)
        for (i, x) in [0.15, 0.5].enumerated() {
            sb.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.002)).press(forDuration: 0.1, thenDragTo: sb.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.8)))
            sleep(3); snap("sheet-\(tag)-\(i)", sb)
        }
    }
}
