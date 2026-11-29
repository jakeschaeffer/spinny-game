import CoreGraphics
import XCTest
@testable import YetAnotherLine

final class GameWorldTests: XCTestCase {
    private let viewHeight: CGFloat = 869
    private let step = GameWorld.Tuning.fixedStep

    private func planet(_ id: Int, x: CGFloat, y: CGFloat, radius: CGFloat = 20) -> Planet {
        Planet(id: id, position: CGPoint(x: x, y: y), radius: radius, style: .rocky, palette: 0, ringTilt: nil)
    }

    private func run(_ world: inout GameWorld, seconds: TimeInterval) -> [WorldEvent] {
        var events: [WorldEvent] = []
        for _ in 0..<Int(seconds / step) where events.isEmpty {
            events = world.step(step)
        }
        return events
    }

    func testReleaseLaunchesAlongTheOrbitTangent() {
        let anchor = planet(1, x: 200, y: 100)
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 280, y: 100),
                              velocity: CGVector(dx: 0, dy: 240), planets: [anchor])

        XCTAssertEqual(world.press(), [.hooked(planetID: 1, combo: 1)])
        XCTAssertEqual(run(&world, seconds: 0.125), [])
        XCTAssertEqual(world.player.distance(to: anchor.position), 80, accuracy: 0.001)

        guard case let .launched(speed)? = world.release().first else { return XCTFail("expected a launch") }
        let radial = CGVector(dx: world.player.x - 200, dy: world.player.y - 100)
        let dot = radial.dx * world.velocity.dx + radial.dy * world.velocity.dy
        XCTAssertEqual(dot / (80 * speed), 0, accuracy: 1e-6, "launch should be perpendicular to the tether")
        XCTAssertEqual(world.speed, speed, accuracy: 1e-6)
        XCTAssertLessThan(world.velocity.dx, 0, "moving up on the right of the planet spins counter-clockwise")
    }

    func testShortTethersWhipAroundFasterAndBigSwingsFlingHarder() {
        let world = GameWorld(viewHeight: viewHeight, player: .zero, velocity: .zero, planets: [])
        XCTAssertGreaterThan(world.spinRate(tether: 30), world.spinRate(tether: 60))
        XCTAssertGreaterThan(world.spinRate(tether: 60), world.spinRate(tether: 150))
        XCTAssertGreaterThan(world.spinRate(tether: 200) / world.spinRate(tether: 100), 0.6,
                             "long tethers should only swing a little slower")

        func launchSpeed(tether: CGFloat) -> CGFloat {
            var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 200 + tether, y: 0),
                                  velocity: CGVector(dx: 0, dy: 240), planets: [planet(1, x: 200, y: 0, radius: 25)])
            _ = world.press()
            _ = world.release()
            return world.speed
        }
        let comboBonus = GameWorld.Tuning.comboSpeedStep
        XCTAssertEqual(launchSpeed(tether: 40), GameWorld.Tuning.launchSpeed + comboBonus, accuracy: 0.01,
                       "tight spins still launch at full speed")
        XCTAssertGreaterThan(launchSpeed(tether: 120), launchSpeed(tether: 60))
        XCTAssertEqual(launchSpeed(tether: 250), GameWorld.Tuning.launchSpeed * GameWorld.Tuning.maxFling + comboBonus,
                       accuracy: 0.01, "the fling is capped")
    }

    func testQuickRehooksBuildACombo() {
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 280, y: 100), velocity: CGVector(dx: 0, dy: 240),
                              planets: [planet(1, x: 200, y: 100), planet(2, x: 200, y: 400)])
        XCTAssertEqual(world.press(), [.hooked(planetID: 1, combo: 1)])
        _ = world.release()
        XCTAssertEqual(run(&world, seconds: 0.5), [])
        XCTAssertEqual(world.press(), [.hooked(planetID: 2, combo: 2)])
        XCTAssertEqual(world.liveCombo, 2)
    }

    func testComboLapsesAfterTheWindow() {
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 280, y: 100), velocity: CGVector(dx: 0, dy: 240),
                              planets: [planet(1, x: 200, y: 100)])
        _ = world.press()
        XCTAssertEqual(run(&world, seconds: 2.5), [], "orbiting is safe")
        _ = world.release()
        XCTAssertEqual(world.press(), [.hooked(planetID: 1, combo: 1)])
    }

    func testHittingAWallInFreeFlightIsFatal() {
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 30, y: 0),
                              velocity: CGVector(dx: -200, dy: 0), planets: [])
        XCTAssertEqual(run(&world, seconds: 1), [.died(.wall)])
    }

    func testWallsAreSolidEvenDuringTheOpeningGracePeriod() {
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 30, y: 0),
                              velocity: CGVector(dx: -200, dy: 0), planets: [], skipGrace: false)
        XCTAssertTrue(world.inGrace)
        XCTAssertEqual(run(&world, seconds: 0.5), [.died(.wall)])
    }

    /// Orbit a planet near the left wall until the comet is past it (x < 0), then let go.
    private func releasedPastTheWall(regrabWindow: TimeInterval, timeScale: Double = 1) -> GameWorld {
        var physics = Physics(gravity: 0)
        physics.regrabWindow = regrabWindow
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 100, y: 0), velocity: CGVector(dx: 0, dy: 240),
                              planets: [planet(1, x: 40, y: 0, radius: 15)], physics: physics)
        world.timeScale = timeScale
        _ = world.press()
        while world.player.x > 0 { XCTAssertEqual(world.step(step), []) }
        _ = world.release()
        return world
    }

    func testGrabbingAgainInsideTheRegrabWindowSavesAnOutOfBoundsRelease() {
        var world = releasedPastTheWall(regrabWindow: 0.1)
        XCTAssertEqual(run(&world, seconds: 0.08), [], "still inside the window")
        XCTAssertEqual(world.press(), [.hooked(planetID: 1, combo: 2)])
        XCTAssertEqual(run(&world, seconds: 1), [], "back on the tether, the swing is safe again")
    }

    func testOutOfBoundsReleaseCrashesWhenTheRegrabWindowCloses() {
        var world = releasedPastTheWall(regrabWindow: 0.1)
        XCTAssertEqual(run(&world, seconds: 0.09), [])
        XCTAssertEqual(run(&world, seconds: 0.05), [.died(.wall)])
    }

    func testRegrabWindowIsRealTimeAtAnyGameSpeed() {
        // At double game speed, 0.1 real seconds is 0.2 seconds of world time.
        var world = releasedPastTheWall(regrabWindow: 0.1, timeScale: 2)
        XCTAssertEqual(run(&world, seconds: 0.18), [])
        XCTAssertEqual(run(&world, seconds: 0.05), [.died(.wall)])
    }

    func testRegrabWindowOffMeansAnImmediateCrash() {
        var world = releasedPastTheWall(regrabWindow: 0)
        XCTAssertEqual(world.step(step), [.died(.wall)])
    }

    func testSettingsSavedBeforeTheRegrabWindowExistedStillLoad() throws {
        let old = Data(#"{"spin":1.2,"tetherEffect":0.5,"launchPower":1,"gravity":0.8}"#.utf8)
        let physics = try JSONDecoder().decode(Physics.self, from: old)
        XCTAssertEqual(physics.spin, 1.2)
        XCTAssertEqual(physics.regrabWindow, Physics().regrabWindow)
    }

    func testOrbitsMayCrossTheWalls() {
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 100, y: 0),
                              velocity: CGVector(dx: 0, dy: 240), planets: [planet(1, x: 40, y: 0, radius: 15)])
        _ = world.press()
        XCTAssertEqual(run(&world, seconds: 1.3), [], "a full swing past x < 0 while tethered is fine")
    }

    func testOrbitingIntoAnotherPlanetIsFatal() {
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 100, y: 0), velocity: CGVector(dx: 0, dy: 240),
                              planets: [planet(1, x: 40, y: 0, radius: 15), planet(2, x: 40, y: 60, radius: 10)])
        XCTAssertEqual(world.press(), [.hooked(planetID: 1, combo: 1)])
        XCTAssertEqual(run(&world, seconds: 1), [.died(.planet(2))])
    }

    func testFallingOffTheBottomEndsTheRun() {
        var world = GameWorld(viewHeight: viewHeight, seed: 7)
        XCTAssertEqual(run(&world, seconds: 30), [.died(.fell)], "the launch lane is clear, so an idle comet falls")
        XCTAssertGreaterThan(world.score, 50)
    }

    func testGeneratedPlanetsNeverCrowdTheLaunchLane() {
        for seed in UInt64(1)...25 {
            let world = GameWorld(viewHeight: viewHeight, seed: seed)
            for planet in world.planets where planet.position.y - planet.radius < GameWorld.Tuning.launchLaneHeight {
                XCTAssertGreaterThan(abs(planet.position.x - 200), planet.radius + GameWorld.Tuning.playerRadius,
                                     "seed \(seed) planet \(planet.id)")
            }
        }
    }

    func testRunsOpenWithFewerPlanetsAndFillInAsYouClimb() {
        let astro = Difficulty.astro.rules
        XCTAssertEqual(astro.rowSpacing(at: 0), astro.startSpacing)
        XCTAssertGreaterThan(astro.rowSpacing(at: 1000), astro.rowSpacing(at: 2000))
        XCTAssertEqual(astro.rowSpacing(at: GameWorld.Tuning.fullDensityHeight), 1)
        XCTAssertEqual(astro.rowSpacing(at: 20_000), 1, "the original density from score 500 up")

        // At full density the first ~800 units would hold about 800 / 90 ≈ 9 planets.
        var total = 0
        for seed in UInt64(1)...25 {
            total += GameWorld(viewHeight: viewHeight, seed: seed).planets.filter { $0.position.y < 800 }.count
        }
        XCTAssertLessThan(Double(total) / 25, 6.5)
    }

    func testEasyHasFewerPlanetsThanAstroAtEveryHeight() {
        for y in stride(from: CGFloat(0), through: 12_000, by: 250) {
            XCTAssertGreaterThan(Difficulty.easy.rules.rowSpacing(at: y), Difficulty.astro.rules.rowSpacing(at: y), "y \(y)")
        }
    }

    /// Flies straight at the left wall with a planet in reach above.
    private func headingForTheWall(_ difficulty: Difficulty) -> GameWorld {
        GameWorld(viewHeight: viewHeight, player: CGPoint(x: 30, y: 0), velocity: CGVector(dx: -200, dy: 0),
                  planets: [planet(1, x: 60, y: 80)], rules: difficulty.rules)
    }

    func testEasyForgivesAWallHitIfYouLatchInTime() {
        var world = headingForTheWall(.easy)
        XCTAssertEqual(run(&world, seconds: 0.5), [.wallHit])
        XCTAssertEqual(run(&world, seconds: 0.2), [], "inside the 300 ms grace")
        XCTAssertEqual(world.press(), [.hooked(planetID: 1, combo: 1)])
        XCTAssertEqual(run(&world, seconds: 1.5), [], "latched, the swing may cross the wall")
    }

    func testEasyWallHitCrashesWhenTheGraceRunsOut() {
        var world = headingForTheWall(.easy)
        XCTAssertEqual(run(&world, seconds: 0.5), [.wallHit])
        XCTAssertEqual(run(&world, seconds: 0.28), [])
        XCTAssertEqual(run(&world, seconds: 0.05), [.died(.wall)])
    }

    func testAstroWallHitIsFatalStraightAway() {
        var world = headingForTheWall(.astro)
        XCTAssertEqual(run(&world, seconds: 0.5), [.died(.wall)])
    }

    func testEasyGraceAlsoCoversAReleasePastTheWallButOnlyOnce() {
        var physics = Physics(gravity: 0)
        physics.regrabWindow = 0.1
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 100, y: 0), velocity: CGVector(dx: 0, dy: 240),
                              planets: [planet(1, x: 40, y: 0, radius: 15)], physics: physics, rules: Difficulty.easy.rules)
        _ = world.press()
        while world.player.x > 0 { XCTAssertEqual(world.step(step), []) }
        XCTAssertEqual(world.release().last, .wallHit)
        XCTAssertEqual(run(&world, seconds: 0.28), [], "Easy's 300 ms, not the 100 ms regrab window")
        XCTAssertEqual(run(&world, seconds: 0.05), [.died(.wall)], "no second grace for the same flight")
    }

    // MARK: Bumpers

    func testBumpersBounceYouOffTheWallALittleSlower() {
        var world = headingForTheWall(.astro)
        world.bumpers = true
        XCTAssertEqual(run(&world, seconds: 0.5), [.bumped])
        XCTAssertEqual(world.velocity.dx, 200 * GameWorld.Tuning.bumperDamping, accuracy: 0.001, "mirrored and slowed")
        XCTAssertEqual(run(&world, seconds: 1), [], "heading back across, nothing else happens")
        XCTAssertGreaterThan(world.player.x, GameWorld.Tuning.wallInset)
    }

    func testBumpersBeatEasysWallGrace() {
        var world = headingForTheWall(.easy)
        world.bumpers = true
        XCTAssertEqual(run(&world, seconds: 0.5), [.bumped], "a bounce, not a LATCH ON! warning")
    }

    func testLatchingAfterABounceLaunchesAtFullSpeed() {
        var bounced = headingForTheWall(.astro)
        bounced.bumpers = true
        _ = run(&bounced, seconds: 0.5)
        XCTAssertEqual(bounced.press(), [.hooked(planetID: 1, combo: 1)])
        _ = run(&bounced, seconds: 0.3)
        guard case let .launched(afterBounce)? = bounced.release().first else { return XCTFail("expected a launch") }

        var clean = GameWorld(viewHeight: viewHeight, player: bounced.player, velocity: .zero,
                              planets: [planet(1, x: 60, y: 80)])
        _ = clean.press()
        guard case let .launched(fresh)? = clean.release().first else { return XCTFail("expected a launch") }
        XCTAssertEqual(afterBounce, fresh, accuracy: 0.001, "the bounce's slowdown ends at the next latch")
    }

    /// Letting go mid-swing can leave the comet past a wall, still heading out.
    func testBumpersBringBackACometThatIsAlreadyPastTheWall() {
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: -30, y: 0), velocity: CGVector(dx: -200, dy: 0),
                              planets: [])
        world.bumpers = true
        XCTAssertEqual(world.step(step), [.bumped], "bounces at once, no regrab window or crash")
        XCTAssertEqual(run(&world, seconds: 1), [], "one bounce only: it's heading back in")
        XCTAssertGreaterThan(world.player.x, GameWorld.Tuning.wallInset, "back inside the walls")
    }

    func testBumpersDontSaveYouFromFalling() {
        var world = GameWorld(viewHeight: viewHeight, seed: 7)
        world.bumpers = true
        XCTAssertEqual(run(&world, seconds: 30), [.died(.fell)])
    }

    /// Plays whole runs with the autopilot: a smoke test that levels stay flyable and the rules hang together.
    func testAutopilotClimbsAndPlanetsLeaveRoomToFly() {
        for difficulty in Difficulty.allCases { autopilotSmokeTest(difficulty) }
    }

    private func autopilotSmokeTest(_ difficulty: Difficulty) {
        var scores: [Int] = []
        var tightestGap = CGFloat.infinity
        for seed in UInt64(1)...12 {
            var world = GameWorld(viewHeight: viewHeight, seed: seed, rules: difficulty.rules)
            var seen: [Int: Planet] = [:]
            var ticks = 0
            while !world.isDead, Double(ticks) * step < 40 {
                if ticks.isMultiple(of: 4) {
                    let wantsHold = world.autopilotWantsHold()
                    if wantsHold != world.isHolding { _ = wantsHold ? world.press() : world.release() }
                    for planet in world.planets { seen[planet.id] = planet }
                }
                _ = world.step(step)
                ticks += 1
            }
            scores.append(world.score)

            let planets = Array(seen.values)
            for (i, a) in planets.enumerated() {
                for b in planets[(i + 1)...] {
                    tightestGap = min(tightestGap, a.position.distance(to: b.position) - a.radius - b.radius)
                }
            }
        }
        let median = scores.sorted()[scores.count / 2]
        XCTAssertGreaterThan(median, 500, "\(difficulty) scores: \(scores)")
        XCTAssertGreaterThan(tightestGap, GameWorld.Tuning.playerRadius * 2 + 10, "\(difficulty)")
        print("autopilot \(difficulty) scores: \(scores.sorted())")
    }

    /// What delay compensation relies on: letting go a moment earlier and flying on lands close to where
    /// a late release would have left the comet, but heading the way the earlier release aimed.
    func testAnEarlierReleaseEndsNearTheLateOneButAimsWhereThePlayerMeant() {
        let anchor = planet(1, x: 200, y: 100)
        var world = GameWorld(viewHeight: viewHeight, player: CGPoint(x: 260, y: 100),
                              velocity: CGVector(dx: 0, dy: 240), planets: [anchor])
        _ = world.press()
        _ = run(&world, seconds: 0.4)

        var early = world
        _ = early.release()
        let aimed = early.velocity
        _ = run(&early, seconds: 0.1)

        var late = world
        _ = run(&late, seconds: 0.1)
        _ = late.release()

        XCTAssertLessThan(early.player.distance(to: late.player), 12, "the correction should be a small nudge")
        let turned = abs(atan2(late.velocity.dy, late.velocity.dx) - atan2(aimed.dy, aimed.dx))
        XCTAssertGreaterThan(min(turned, 2 * .pi - turned), 0.3, "0.1 s late is a very different launch direction")
        XCTAssertEqual(early.velocity.dx, aimed.dx, accuracy: 0.01)
    }
}
