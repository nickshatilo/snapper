import XCTest
@testable import Snapper

final class AreaSelectorTests: XCTestCase {
    /// Two displays side by side, the left one with a negative origin.
    private let displays = [CGRect(x: -100, y: 0, width: 100, height: 200), CGRect(x: 0, y: 0, width: 200, height: 200)]
    private let frame = AreaFrame(rect: CGRect(x: 20, y: 40, width: 100, height: 60))

    func testPressingTheFrameTakesHoldOfItsSidesOrItsMiddle() {
        XCTAssertEqual(frame.grip(at: CGPoint(x: 70, y: 70)), .init())
        XCTAssertEqual(frame.grip(at: CGPoint(x: 16, y: 104)), .init(x: -1, y: 1))
        XCTAssertEqual(frame.grip(at: CGPoint(x: 70, y: 38)), .init(x: 0, y: -1))
        XCTAssertNil(frame.grip(at: CGPoint(x: 70, y: 20)))
        let tiny = AreaFrame(rect: CGRect(x: 0, y: 0, width: 8, height: 8))
        XCTAssertEqual(tiny.grip(at: CGPoint(x: 4, y: 4)), .init(), "A tiny area can still be moved")
    }

    func testMovingKeepsTheSizeAndStaysOnTheDisplays() {
        let moved = frame.dragged(.init(), by: CGPoint(x: -500, y: 25), within: displays)
        XCTAssertEqual(moved.rect, CGRect(x: -100, y: 65, width: 100, height: 60))
    }

    func testResizingMovesOnlyTheHeldSidesAndNeverTurnsInsideOut() {
        let wider = frame.dragged(.init(x: 1, y: -1), by: CGPoint(x: 10, y: -10), within: displays)
        XCTAssertEqual(wider.rect, CGRect(x: 20, y: 30, width: 110, height: 70))
        let largest = frame.dragged(.init(x: 1, y: 1), by: CGPoint(x: 999, y: 999), within: displays)
        XCTAssertEqual(largest.rect, CGRect(x: 20, y: 40, width: 180, height: 160))
        let smallest = frame.dragged(.init(x: -1), by: CGPoint(x: 999, y: 0), within: displays)
        XCTAssertEqual(smallest.rect, CGRect(x: 114, y: 40, width: 6, height: 60))
    }

    func testLastAreaFollowsItsDisplayAndIsIgnoredWhenItNoLongerFits() throws {
        func screen(_ id: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> LastArea.Screen {
            .init(id: id, frame: CGRect(x: x, y: y, width: width, height: height))
        }
        let laptop = screen("laptop", 0, 0, 1000, 800), monitor = screen("monitor", 1000, 100, 1600, 900)
        let onMonitor = try XCTUnwrap(LastArea(CGRect(x: 1100, y: 600, width: 300, height: 200), on: [laptop, monitor]))
        let restored = try JSONDecoder().decode(LastArea.self, from: JSONEncoder().encode(onMonitor))
        XCTAssertEqual(restored.rect(on: [laptop, monitor]), CGRect(x: 1100, y: 600, width: 300, height: 200))
        XCTAssertEqual(restored.rect(on: [laptop, screen("monitor", -1600, 0, 1600, 900)]),
                       CGRect(x: -1500, y: 500, width: 300, height: 200), "It moves with its display")
        XCTAssertNil(restored.rect(on: [laptop]))
        XCTAssertNil(
            restored.rect(on: [laptop, screen("monitor", 1000, 100, 350, 900), screen("third", 1350, 100, 900, 900)]),
            "It must not reach onto a neighbour when its own display gets smaller"
        )
        XCTAssertNil(LastArea(CGRect(x: 900, y: 200, width: 400, height: 100), on: [laptop, monitor]))
    }

    func testAnOpenAreaNeverLeavesTheDisplays() throws {
        // Nothing is above the short display on the right.
        let uneven = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 600, height: 400)]
        let tall = AreaFrame(rect: CGRect(x: 850, y: 700, width: 100, height: 60))
        XCTAssertEqual(tall.dragged(.init(), by: CGPoint(x: 160, y: 0), within: uneven).rect,
                       CGRect(x: 994, y: 700, width: 100, height: 60))
        XCTAssertEqual(tall.dragged(.init(), by: CGPoint(x: 500, y: 0), within: uneven).rect,
                       CGRect(x: 1350, y: 394, width: 100, height: 60), "The short display is nearer now")

        let across = AreaFrame(rect: CGRect(x: 900, y: 500, width: 400, height: 200))
        let narrow = across.dragged(.init(x: -1), by: CGPoint(x: 300, y: 0), within: uneven).rect
        XCTAssertEqual(narrow, CGRect(x: 994, y: 500, width: 306, height: 200))
        XCTAssertEqual(AreaFrame.visiblePart(of: narrow, on: uneven), CGRect(x: 994, y: 500, width: 6, height: 200))
        XCTAssertNil(AreaFrame.visiblePart(of: CGRect(x: 1100, y: 500, width: 50, height: 50), on: uneven))
    }

    @MainActor
    func testKeysHeldWhileFreezingAreAlwaysGivenBack() {
        var held: [EarlyKeys.Key: () -> Void] = [:], pressed: [EarlyKeys.Key] = []
        var enterIsDown = false, keyUps: UInt32 = 7
        func keys(limit: TimeInterval = 60) -> EarlyKeys {
            EarlyKeys(limit: limit, isEnterDown: { enterIsDown }, keyUps: { keyUps }, hold: { key, action in
                held[key] = action
                return { held[key] = nil }
            }, pressed: { pressed.append($0) })
        }
        let both: Set<EarlyKeys.Key> = [.enter, .escape]
        func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

        var early: EarlyKeys? = keys()
        XCTAssertEqual(Set(held.keys), both)
        early?.release()
        XCTAssertEqual(Set(held.keys), [])

        early = keys()
        early = nil
        XCTAssertEqual(Set(held.keys), [], "Closing the selector gives them back")

        early = keys(limit: 0.05)
        wait(0.2)
        XCTAssertEqual(Set(held.keys), [], "A slow freeze gives them back")

        // Return still down from the palette is held at once, but only the
        // next press counts.
        enterIsDown = true
        early = keys()
        XCTAssertEqual(Set(held.keys), both)
        held[.enter]?()
        XCTAssertEqual(pressed, [])
        keyUps += 1
        held[.enter]?()
        held[.escape]?()
        XCTAssertEqual(pressed, [.enter, .escape])
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(Set(held.keys), both, "One pressed just before is still on its way")
        wait(0.4)
        XCTAssertEqual(Set(held.keys), [], "Snapper has the keyboard now")

        withExtendedLifetime(early) {}
    }

    @MainActor
    func testFocusThatArrivesAfterACancelIsHandedBack() {
        var isActive = false, handedBack = 0
        func restorer() -> FocusRestorer {
            FocusRestorer(previousApplication: .current, system: .init(
                isActive: { isActive }, activate: {}, handBack: { _ in handedBack += 1; isActive = false }
            ))
        }
        func activate() {
            isActive = true
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        }

        let cancelledEarly = restorer()
        cancelledEarly.takeFocus()
        cancelledEarly.restore()
        XCTAssertEqual(handedBack, 0)
        activate()
        XCTAssertEqual(handedBack, 1)
        activate()
        XCTAssertEqual(handedBack, 1, "The user may open Snapper later")

        isActive = false
        let used = restorer()
        used.takeFocus()
        activate()
        XCTAssertEqual(handedBack, 1, "The selector is open and needs the focus")
        used.restore()
        XCTAssertEqual(handedBack, 2)

        // A new selector must not lose its focus to the one before.
        let before = restorer(), after = restorer()
        before.takeFocus()
        before.restore()
        after.takeFocus()
        activate()
        XCTAssertEqual(handedBack, 2)
        after.restore()
        XCTAssertEqual(handedBack, 3)
    }

    func testFullScreenCaptureUsesTheDisplayTheMouseIsOn() {
        // CG coordinates: a second display to the left of and above the main one.
        let frames = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: -1600, y: -100, width: 1600, height: 900)]
        XCTAssertEqual(ScreenCaptureService.displayIndex(at: CGPoint(x: 0, y: 400), in: frames), 0)
        XCTAssertEqual(ScreenCaptureService.displayIndex(at: CGPoint(x: -0.5, y: 400), in: frames), 1)
        XCTAssertEqual(ScreenCaptureService.displayIndex(at: CGPoint(x: 1000, y: 400), in: frames), 0)
        XCTAssertEqual(ScreenCaptureService.displayIndex(at: CGPoint(x: -300, y: -101), in: frames), 1)
        XCTAssertNil(ScreenCaptureService.displayIndex(at: .zero, in: []))
    }

    func testAnUpdateKeepsAllDisplaysForPeopleWhoHadThem() throws {
        func captureAllDisplays(_ setUp: (UserDefaults, URL) throws -> Void) throws -> Bool {
            let suite = "AreaSelectorTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let history = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
            try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
            defer {
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: history)
            }
            try setUp(defaults, history)
            let first = AppState(defaults: defaults, historyDirectory: history).captureAllDisplays
            // By the next launch, a new user has finished setup and has a store.
            defaults.set(true, forKey: Constants.Keys.hasLaunchedBefore)
            try Data().write(to: history.appendingPathComponent("History.store"))
            XCTAssertEqual(AppState(defaults: defaults, historyDirectory: history).captureAllDisplays, first)
            return first
        }
        XCTAssertFalse(try captureAllDisplays { _, _ in })
        XCTAssertTrue(try captureAllDisplays { defaults, _ in defaults.set(true, forKey: Constants.Keys.hasLaunchedBefore) })
        // They closed the welcome window without finishing it.
        XCTAssertTrue(try captureAllDisplays { defaults, _ in defaults.set(false, forKey: Constants.Keys.freezeScreen) })
        XCTAssertTrue(try captureAllDisplays { _, history in
            try Data().write(to: history.appendingPathComponent("History.store"))
        })
    }
}
