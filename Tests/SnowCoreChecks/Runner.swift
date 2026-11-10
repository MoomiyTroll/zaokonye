import Foundation

// A small standalone runner keeps `make test` usable with Command Line Tools,
// whose distribution doesn't include the XCTest framework.
private var failures = 0
private var assertions = 0

private func record(_ success: Bool, _ detail: String, file: StaticString, line: UInt) {
    assertions += 1
    if !success {
        failures += 1
        print("  FAIL \(file):\(line): \(detail)")
    }
}

func expectTrue(_ value: @autoclosure () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
    record(value(), "Expected true", file: file, line: line)
}
func expectFalse(_ value: @autoclosure () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
    record(!value(), "Expected false", file: file, line: line)
}
func expectEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #filePath, line: UInt = #line) {
    record(a == b, "\(a) != \(b)", file: file, line: line)
}
func expectEqual(_ a: Double, _ b: Double, accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    record(abs(a - b) <= accuracy, "\(a) != \(b) ± \(accuracy)", file: file, line: line)
}
func expectGreater<T: Comparable>(_ a: T, _ b: T, file: StaticString = #filePath, line: UInt = #line) {
    record(a > b, "\(a) must be > \(b)", file: file, line: line)
}
func expectLess<T: Comparable>(_ a: T, _ b: T, file: StaticString = #filePath, line: UInt = #line) {
    record(a < b, "\(a) must be < \(b)", file: file, line: line)
}
func expectAtMost<T: Comparable>(_ a: T, _ b: T, file: StaticString = #filePath, line: UInt = #line) {
    record(a <= b, "\(a) must be <= \(b)", file: file, line: line)
}
func expectNil<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) {
    record(value == nil, "Expected nil", file: file, line: line)
}

@main
enum SnowCoreChecks {
    static func main() {
        let geometry = GeometryTests(), physics = SnowPhysicsTests(), winter = WinterTests(), snowman = SnowmanTests(), field = FieldTests(), seasons = SeasonTests()
        let checks: [(String, () -> Void)] = [
            ("Desktop Dock backdrop with three window sizes", geometry.testDesktopDockBackdropDoesNotHideOrdinaryWindows),
            ("Screenshot UI overlay does not hide windows", testSystemOverlayDoesNotHideWindows),
            ("Snowball at the snowman", testSnowballHitsSnowman),
            ("Visible Dock and fullscreen apps", geometry.testVisibleDockAndFullscreenApplicationRemainSurfaces),
            ("Dock backdrop on offset display", geometry.testDockBackdropOnOffsetDisplayDoesNotHideWindows),
            ("Foreground occlusion", geometry.testForegroundWindowClipsSnowOnBackgroundWindow),
            ("Offscreen and menu bar filtering", geometry.testOffscreenAndMenuBarWindowsHaveNoSnowSurface),
            ("Multiple display coordinates", geometry.testDisplayCoordinatesToLeftAndAbovePrimary),
            ("Ground occlusion", geometry.testGroundDoesNotShowThroughForegroundWindows),
            ("Accumulation and bounded particles", physics.testSnowAccumulatesAndStaysWithinDepthLimit),
            ("Deterministic simulation", physics.testSeededSimulationIsDeterministic),
            ("Wind travel", physics.testWindChangesHorizontalTravel),
            ("Sleep delta and invalid input", physics.testDeltaIsClampedAfterSleepAndRejectsInvalidTime),
            ("Moving and resizing windows", physics.testSnowFollowsWindowMoveAndResizesWithoutReset),
            ("Covered snow removal", physics.testCoveredBinsLoseSnow),
            ("Mitten and temporary debris", physics.testMittenClearsSnowAndCreatesShortLivedDebris),
            ("Detached pieces, gravity, rotation and momentum", physics.testBrushDetachesPiecesWithMomentum),
            ("Pieces break on lower windows and expire", physics.testPiecesBreakOnLowerWindowAndExpire),
            ("Shovel dislodges a wider strip", physics.testShovelDislodgesWiderStripThanMitten),
            ("Piece budget and clearing", physics.testPieceBudgetAndClear),
            ("Disabled accumulation", physics.testNoAccumulationStillLetsSnowfallRun),
            ("Rolling and resting snowball", physics.testRollingGrowsBallAndKeepsItOnSurface),
            ("Hand-built snowman", physics.testThreeHandPlacedBallsBecomeSnowman),
            ("Clear and mouse capture", physics.testClearRemovesPilesBallsAndCapture),
            ("Shaking a window throws snow and balls off", winter.testShakingThrowsDriftOffAndTopplesBalls),
            ("Dragged window: snow lags and spills", winter.testSteadyDragShiftsSnowToTrailingEdgeAndSpills),
            ("Icicles grow, are clickable and shatter", winter.testIciclesGrowUnderOldDriftsAndBreak),
            ("Active window thaws and drips", winter.testActiveWindowThawsAndDrips),
            ("Thrown snowball splats on the window face", winter.testFlickThrowsBallThatSplatsOnWindowFace),
            ("Finger groove only while pressed", winter.testFingerCarvesLastingGrooveOnlyWhilePressed),
            ("Frost creeps, melts and recedes", winter.testFrostCreepsWhenIdleMeltsAndRecedes),
            ("Static snowman blinks and faces the cursor", winter.testSnowmanBlinksAndFacesCursor),
            ("Finished snowman comes alive (and petrifies when off)", snowman.testCompletedSnowmanComesAliveAndCanBeSwitchedOff),
            ("Climb target selection", snowman.testClimbTargetSelection),
            ("Jump lands on a higher window", snowman.testJumpLandsOnHigherWindow),
            ("Climbs a window side onto its top", snowman.testClimbsWindowSideOntoTop),
            ("High fall shatters, pieces reassemble", snowman.testHighFallShattersAndReassembles),
            ("Short fall lands on its feet", snowman.testShortFallLandsOnFeet),
            ("Soft drop lands, hard throw shatters", snowman.testSoftDropLandsAndHardThrowShatters),
            ("Throw into a window side shatters", snowman.testThrowIntoWindowSideShatters),
            ("Click makes a happy hop", snowman.testClickMakesHappyHop),
            ("Shaking the window knocks it off", snowman.testShakeKnocksSnowmanOff),
            ("Rides a moving window", snowman.testRidesMovingWindow),
            ("Autonomous life stays on surfaces", snowman.testAutonomousLifeStaysOnSurfaces),
            ("Mitten and shovel emit scrape events", snowman.testBrushEmitsScrapeEvents),
            ("GPU snow density by mode, area and quality", field.testFieldDensityScalesWithModeAndArea),
            ("GPU flakes move continuously across clock wraps", field.testFlakesMoveContinuouslyAndWrapWithoutJumps),
            ("Analytic accumulation: open, sheltered, covered", field.testAnalyticAccumulationRespectsCoverAndShelter),
            ("Full drifts stop changing every frame", field.testDriftsStopChangingOnceFull),
            ("Menu bar inset caps drifts and clicks", field.testMenuBarInsetCapsDriftsAndClicks),
            ("Drift returns with its window", field.testDriftComesBackWithItsWindow),
            ("No icicles on the Dock", field.testNoIciclesOnTheDock),
            ("Snowman stays under the ceiling", field.testSnowmanStaysUnderTheCeiling),
            ("Season switch clears incompatible layers smoothly", seasons.testSeasonSwitchClearsIncompatibleLayers),
            ("Summer rain accumulates nothing", seasons.testSummerAccumulatesNothing),
            ("Leaves: at most 40 per window, rustle away", seasons.testLeavesStayBoundedAndRustleAway),
            ("Fireflies: bounded, summer nights only, avoid the cursor", seasons.testFirefliesBoundedAndOnlyOnSummerNights),
            ("Icicles, frost and snowmen are winter-only", seasons.testWinterOnlyFeaturesStopOutsideWinter)
        ]
        let start = Date()
        for (name, body) in checks {
            let before = failures
            body()
            print("\(failures == before ? "PASS" : "FAIL") \(name)")
        }
        print("\(checks.count) checks, \(assertions) assertions, \(failures) failures (\(String(format: "%.3f", Date().timeIntervalSince(start)))s)")
        if failures > 0 { exit(1) }
    }
}
