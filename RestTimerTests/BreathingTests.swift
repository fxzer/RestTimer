import XCTest
@testable import RestTimer

final class BreathingTests: XCTestCase {
    func testBreathChangesDirectionAtExtremesAndKeepsRotating() {
        for (second, inhaling, expansion) in [(0, true, 0.0), (2, true, 0.375), (4, false, 0.75),
                                              (6, false, 0.375), (8, true, 0.0), (12, false, 0.75)] {
            let phase = BreathingPhase(elapsed: Double(second))
            XCTAssertEqual(phase.inhaling, inhaling)
            XCTAssertEqual(phase.expansion, expansion, accuracy: 1e-8)
            XCTAssertEqual(phase.elapsed, Double(second))
        }
    }

    func testThemePreservesBreathingClockAndModeEntryRestartsIt() {
        let windows = BreakWindowManager()
        let manager = TimerManager(breakWindowManager: windows, autoStart: false)
        let original = manager.settings
        defer { manager.settings = original }
        manager.settings.breakMode = .stretch
        let session = windows.displaySession
        session.prepareSession(totalBreakSeconds: 60, themeSetting: .midnightViolet)
        let initial = session.breathingStartedAt
        manager.settings.breakMode = .spiral
        let started = session.breathingStartedAt
        XCTAssertGreaterThan(started, initial)
        manager.settings.breakGradientTheme = .warmPaper
        session.selectTheme(manager.settings.breakGradientTheme)
        XCTAssertEqual(session.breathingStartedAt, started)
        manager.settings.breakMode = .stretch
        manager.settings.breakMode = .spiral
        XCTAssertGreaterThan(session.breathingStartedAt, started)
    }

    func testModeMigrationAndPersistence() throws {
        let decoder = JSONDecoder()
        for (guide, expected) in [(true, BreakMode.stretch), (false, .simple)] {
            let data = Data("{\"enableBreakExerciseGuide\":\(guide)}".utf8)
            XCTAssertEqual(try decoder.decode(TimerSettings.self, from: data).breakMode, expected)
        }
        for mode in BreakMode.allCases {
            var settings = TimerSettings.default
            settings.breakMode = mode
            let data = try JSONEncoder().encode(settings)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("enableBreakExerciseGuide"))
            XCTAssertEqual(try decoder.decode(TimerSettings.self, from: data), settings)
        }
    }

    func testAllThemesHaveDistinctBreathingColorsAndPreserveViolet() {
        let themes = BreakGradientTheme.concreteThemes
        let palettes = themes.map { $0.breathingPalette }
        XCTAssertEqual(Set(palettes.map(\.base)).count, themes.count)
        XCTAssertEqual(Set(palettes.map(\.ring)).count, themes.count)
        let violet = BreakGradientTheme.midnightViolet.breathingPalette
        XCTAssertEqual(violet.base, SIMD3(0.32, 0.39, 1))
        XCTAssertEqual(violet.highlight, SIMD3(0.78, 0.66, 1))
        XCTAssertEqual(violet.ring, SIMD3(0.83, 0.80, 1))
    }

    func testRapidSwitchUsesIntermediatePaletteAndPreservesRotation() throws {
        let session = BreakDisplaySession()
        session.prepareSession(totalBreakSeconds: 120, themeSetting: .midnightViolet)
        let clock = session.breathingStartedAt
        let violet = session.displayedTheme.breathingPalette
        session.selectTheme(.warmPaper)
        let warm = session.displayedTheme.breathingPalette
        let fade = try XCTUnwrap(session.breathingFade)
        XCTAssertEqual(fade.from, violet)
        let middle = fade.palette(toward: warm, at: fade.startedAt + BreathingFade.duration / 2)
        XCTAssertEqual(middle.base.x, (violet.base.x + warm.base.x) / 2, accuracy: 0.0001)
        XCTAssertEqual(middle.ring.z, (violet.ring.z + warm.ring.z) / 2, accuracy: 0.0001)
        XCTAssertEqual(fade.palette(toward: warm, at: fade.startedAt + 1), warm)
        session.advanceAutoTheme()
        let next = try XCTUnwrap(session.breathingFade)
        XCTAssertEqual(next.from, fade.palette(toward: warm, at: next.startedAt))
        XCTAssertEqual(session.breathingStartedAt, clock)
        session.prepareSession(totalBreakSeconds: 120, themeSetting: .autoDayNight)
        XCTAssertNil(session.breathingFade)
        XCTAssertNotEqual(session.displayedTheme, .autoDayNight)
    }
}
