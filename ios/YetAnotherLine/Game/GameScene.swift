import SpriteKit
import UIKit

/// Renders a `GameWorld` and feeds it touches. The scene matches the view's size in points; the world
/// layer and the screen-fixed layer are scaled so the 400-unit-wide playfield spans a phone's screen
/// exactly. On a wide screen (Apple TV) the playfield is a column in the middle and the starfield
/// carries on to either side.
final class GameScene: SKScene {
    /// The widest the playfield gets, as a fraction of the view's height.
    static let maxPlayfieldAspect: CGFloat = 0.6

    /// The playfield's width in view points.
    static func playfieldWidth(in size: CGSize) -> CGFloat {
        min(size.width, size.height * maxPlayfieldAspect)
    }

    enum Mode {
        /// Menu backdrop: the autopilot flies a silent demo run.
        case attract
        case playing
        /// The comet just exploded; the game-over card follows shortly.
        case dying
        case gameOver
    }

    weak var model: GameModel?
    var feedback: Feedback?
    var speedMultiplier: CGFloat = 1 {
        didSet { world.timeScale = Double(runSpeed) }
    }
    var showsOrbitGuide = true
    /// Bouncy walls for the run in progress. The menu's demo run never has them.
    var bumpers = false {
        didSet {
            world.bumpers = bumpers
            walls.setBumpers(bumpers)
        }
    }
    var tracesPath = true {
        didSet { traceNode.isHidden = !tracesPath }
    }
    var physics = Physics() {
        didSet { world.physics = physics }
    }
    /// Real seconds between the game drawing a frame and the player's reaction to it arriving back:
    /// the TV's picture processing plus the remote. Inputs are applied that far in the past. See `applyInput`.
    var inputDelay: TimeInterval = 0
    /// Recent states of the world, oldest first, for applying an input in the past.
    private var history: [GameWorld] = []

    private(set) var mode: Mode = .attract
    /// Whether the run is the learning mode: no best scores, a finish line, and the orbit guide always on.
    private(set) var isLesson = false
    private(set) var world: GameWorld
    private var isGamePaused = false
    private var lastUpdateTime: TimeInterval?
    private var clock: TimeInterval = 0
    /// Everything holding right now: fingers on a phone, the remote's touch surface and buttons on Apple TV.
    private var holds = Set<AnyHashable>()
    private var shakeRemaining: TimeInterval = 0
    private var shakeStrength: CGFloat = 0
    private var reportedScore = -1
    private var reportedCombo = -1
    private var bestToBeat = 0
    private var celebratedBest = false
    private var highlightedID: Int?
    private var guideTargetID: Int?
    private var demoRestartAt: TimeInterval?
    private var planetSignature = [-1, -1, -1]
    private var trace = Trace()
    private var shownEggs = Set<EasterEgg>()
    /// The camera has pulled back to show the whole trace and no longer follows the world.
    private var isFramingTrace = false
    private var framedRect: CGRect?

    private let cam = SKCameraNode()
    /// Camera child in world units: things pinned to the screen (background, walls, flashes, banners).
    private let screenLayer = SKNode()
    private let backdrop = Backdrop()
    private let walls = WallsNode()
    private let flash = SKSpriteNode(color: .white, size: .zero)
    /// Easter eggs pass in the far distance: pinned to the screen, behind everything in the world.
    private let eggLayer = SKNode()
    private let worldLayer = SKNode()
    private let markerLayer = SKNode()
    private let planetLayer = SKNode()
    private let guideRing = SKShapeNode()
    private let tether = TetherNode()
    private let trail = TrailNode()
    private let traceNode = TraceNode()
    private let player = PlayerNode()
    private var planetNodes: [Int: PlanetNode] = [:]
    private var markerNodes: [Int: SKNode] = [:]
    private var bestLine: SKNode?
    /// Points per world unit.
    private var unit: CGFloat = 1
    /// Size of the view in world units.
    private var visibleHeight: CGFloat { size.height / unit }
    private var visible: CGSize { CGSize(width: size.width / unit, height: visibleHeight) }
    /// How fast a live run plays: the game speed setting times the mode's own speed.
    private var runSpeed: CGFloat { speedMultiplier * CGFloat(world.rules.speed) }

    #if DEBUG
    private let debugAutopilot = ProcessInfo.processInfo.arguments.contains("-autopilot")
    /// `-perf` prints the frame rate every few seconds, to measure on a real device.
    private var perf: PerfProbe? = ProcessInfo.processInfo.arguments.contains("-perf") ? PerfProbe() : nil
    /// `-eggs` shows the easter eggs at a tenth of their heights, to check them quickly.
    private let eggHeightScale = ProcessInfo.processInfo.arguments.contains("-eggs") ? 10 : 1
    #else
    private let debugAutopilot = false
    private let eggHeightScale = 1
    #endif

    override init(size: CGSize) {
        world = GameWorld(viewHeight: size.height * GameWorld.Tuning.width / max(GameScene.playfieldWidth(in: size), 1),
                          seed: .random(in: 0...UInt64.max))
        super.init(size: size)
        scaleMode = .resizeFill
        anchorPoint = .zero
        backgroundColor = Theme.spaceBottom
        Textures.shared.prewarm()
        buildNodeTree()
    }

    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildNodeTree() {
        addChild(cam)
        camera = cam
        cam.addChild(screenLayer)
        backdrop.zPosition = -100
        walls.zPosition = 50
        flash.zPosition = 90
        flash.alpha = 0
        flash.blendMode = .add
        eggLayer.zPosition = -50
        for node in [backdrop, eggLayer, walls, flash] { screenLayer.addChild(node) }

        addChild(worldLayer)
        markerLayer.zPosition = 1
        guideRing.zPosition = 4
        planetLayer.zPosition = 10
        traceNode.zPosition = 14
        trail.zPosition = 15
        tether.zPosition = 18
        player.zPosition = 20
        for node in [markerLayer, guideRing, planetLayer, traceNode, trail, tether, player] { worldLayer.addChild(node) }
        player.tail.targetNode = worldLayer

        guideRing.lineWidth = 1.4
        guideRing.blendMode = .add
        guideRing.isHidden = true
        guideRing.run(.repeatForever(.rotate(byAngle: -.pi * 2, duration: 24)))

        layoutForSize()
    }

    private func layoutForSize() {
        guard size.width > 0, size.height > 0 else { return }
        unit = GameScene.playfieldWidth(in: size) / GameWorld.Tuning.width
        worldLayer.setScale(unit)
        screenLayer.setScale(unit)
        let visible = visible
        backdrop.build(for: visible)
        walls.layout(height: visible.height)
        flash.size = CGSize(width: visible.width + 60, height: visible.height + 60)
        world.viewHeight = visible.height
        updateCamera(0)
    }

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        guard cam.parent != nil, oldSize != size else { return }
        layoutForSize()
    }

    // MARK: Runs

    func showAttract() {
        mode = .attract
        isLesson = false
        bumpers = false
        beginRun()
    }

    func startGame(rules: Rules) {
        mode = .playing
        isLesson = false
        beginRun(rules: rules)
        feedback?.prepare()
    }

    func startLesson(rules: Rules) {
        mode = .playing
        isLesson = true
        beginRun(rules: rules)
        feedback?.prepare()
    }

    /// The lesson is passed: the autopilot takes over and flies on behind the results card.
    func finishLesson() {
        holds.removeAll()
        mode = .attract
        bumpers = false
    }

    func setGamePaused(_ paused: Bool) {
        isGamePaused = paused
        isPaused = paused
        holds.removeAll()
        lastUpdateTime = nil
    }

    private func beginRun(rules: Rules = Rules()) {
        isGamePaused = false
        isPaused = false
        removeAction(forKey: "gameOver")
        world = GameWorld(viewHeight: visibleHeight, seed: .random(in: 0...UInt64.max), physics: physics, rules: rules)
        world.timeScale = Double(runSpeed)
        world.bumpers = bumpers
        holds.removeAll()
        clock = 0
        reportedScore = -1
        reportedCombo = -1
        celebratedBest = false
        highlightedID = nil
        guideTargetID = nil
        demoRestartAt = nil
        shakeRemaining = 0

        planetNodes.values.forEach { $0.removeFromParent() }
        planetNodes.removeAll()
        markerNodes.values.forEach { $0.removeFromParent() }
        markerNodes.removeAll()
        bestLine?.removeFromParent()
        bestLine = nil
        bestToBeat = isLesson ? 0 : model?.best ?? 0
        if mode == .playing, isLesson {
            let line = makeLine(y: CGFloat(Lesson.goal) * GameWorld.Tuning.unitsPerPoint, label: "FINISH \(Lesson.goal)",
                                color: Theme.cyan, alpha: 0.6, alignRight: true)
            markerLayer.addChild(line)
            bestLine = line
        } else if mode == .playing, bestToBeat > 0 {
            let line = makeLine(y: CGFloat(bestToBeat) * GameWorld.Tuning.unitsPerPoint, label: "BEST \(bestToBeat)",
                                color: Theme.gold, alpha: 0.55, alignRight: true)
            markerLayer.addChild(line)
            bestLine = line
        }

        cam.removeAction(forKey: "frameTrace")
        cam.setScale(1)
        isFramingTrace = false
        framedRect = nil
        for node in [planetLayer, markerLayer, walls] {
            node.removeAllActions()
            node.alpha = 1
        }
        history.removeAll()
        trace = Trace()
        traceNode.reset()
        shownEggs.removeAll()
        eggLayer.removeAllChildren()

        guideRing.isHidden = true
        tether.hide()
        trail.reset()
        player.reset(at: world.player)
        syncPlanets(force: true)
        updateCamera(0)
    }

    // MARK: Input

    /// Something started holding. The comet latches on the first hold and stays latched until the last ends.
    /// `age` is how long ago the input happened, in real seconds, when that's known.
    func holdBegan(_ id: AnyHashable, age: TimeInterval = 0) {
        guard mode == .playing, !isGamePaused else { return }
        let wasIdle = holds.isEmpty
        holds.insert(id)
        if wasIdle { pressDown(delay: inputDelay + age) }
    }

    func holdEnded(_ id: AnyHashable, age: TimeInterval = 0) {
        guard holds.remove(id) != nil else { return }
        if holds.isEmpty, mode == .playing { liftUp(delay: inputDelay + age) }
    }

    // On Apple TV the remote's touches and clicks arrive through `RemoteWindow` instead.
    #if !os(tvOS)
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        touches.forEach { holdBegan($0) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        touches.forEach { holdEnded($0) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touches.forEach { holdEnded($0) }
    }
    #endif

    private func pressDown(delay: TimeInterval = 0) {
        applyInput(delay: delay) { $0.press() }
        player.setHolding(true)
    }

    private func liftUp(delay: TimeInterval = 0) {
        applyInput(delay: delay) { $0.release() }
        player.setHolding(false)
    }

    /// Applies a press or release `delay` real seconds in the past, then replays the world up to now.
    ///
    /// On a TV the player reacts to a picture that is already old, and the reaction takes time to come
    /// back. Letting go "now" would launch from wherever the comet has swung to since, tens of degrees
    /// round from where the player saw it. So the world goes back to what was on screen at the time,
    /// takes the input there, and catches up. The comet ends a few units from where it was drawn, on
    /// the path the player meant.
    private func applyInput(delay: TimeInterval, _ input: (inout GameWorld) -> [WorldEvent]) {
        let lag = min(max(delay, 0), GameScene.maxInputDelay) * Double(runSpeed)
        // History starts again at each input, so this never goes back past the previous one.
        guard lag > 0.002, !world.isDead, var past = history.last(where: { $0.time <= world.time - lag }) ?? history.first,
              past.time < world.time else {
            handle(input(&world))
            history.removeAll()
            return
        }
        let now = world.time
        var events = GameScene.run(&past, until: now - lag)
        events += input(&past)
        events += GameScene.run(&past, until: now)
        world = past
        history.removeAll()
        handle(events)
    }

    /// The longest delay worth correcting for. Past this the comet's jump would show.
    static let maxInputDelay: TimeInterval = 0.3

    private static func run(_ world: inout GameWorld, until time: TimeInterval) -> [WorldEvent] {
        var events: [WorldEvent] = []
        while !world.isDead, time - world.time > 1e-6 {
            events += world.step(min(GameWorld.Tuning.fixedStep, time - world.time))
        }
        return events
    }

    // MARK: Frame loop

    override func update(_ currentTime: TimeInterval) {
        #if DEBUG
        let updateStarted = CACurrentMediaTime()
        defer { perf?.frame(at: currentTime, updateTook: CACurrentMediaTime() - updateStarted, scene: self) }
        #endif
        let dt = min(currentTime - (lastUpdateTime ?? currentTime), 1.0 / 20.0)
        lastUpdateTime = currentTime
        if isGamePaused {
            isPaused = true
            return
        }

        switch mode {
        case .attract:
            if let restartAt = demoRestartAt {
                clock += dt
                if clock >= restartAt { beginRun() }
            } else {
                advance(by: dt, autopilot: true)
            }
        case .playing:
            advance(by: dt * runSpeed, autopilot: debugAutopilot)
        case .dying, .gameOver:
            clock += dt
        }

        updateCamera(dt)
        backdrop.update(cameraBottom: world.cameraBottom)
        renderWorld()
    }

    private func advance(by dt: TimeInterval, autopilot: Bool) {
        guard dt > 0, !world.isDead else { return }
        if autopilot {
            let wantsHold = world.autopilotWantsHold()
            if wantsHold != world.isHolding { wantsHold ? pressDown() : liftUp() }
        }
        clock += dt
        // Equal sub-steps (rather than a fixed step plus remainder) keep motion smooth at any refresh rate.
        let steps = max(1, Int((dt / GameWorld.Tuning.fixedStep).rounded(.up)))
        let h = dt / Double(steps)
        for _ in 0..<steps {
            handle(world.step(h))
            if world.isDead { break }
        }
        if !world.isDead {
            trail.add(world.player, at: clock)
            if mode == .playing { recordTrace(world.player) }
        }
        if mode == .playing, inputDelay > 0, !world.isDead {
            history.append(world)
            let oldest = world.time - GameScene.maxInputDelay * Double(runSpeed) - 0.1
            if let keep = history.lastIndex(where: { $0.time <= oldest }), keep > 0 { history.removeFirst(keep) }
        }
    }

    private func recordTrace(_ point: CGPoint) {
        let count = trace.points.count
        trace.add(point)
        if trace.points.count > count { traceNode.add(point) }
    }

    /// The run's whole line, or nil when Trace path is off or there's nothing to show.
    var finishedTrace: Trace? {
        tracesPath && !isLesson && trace.points.count > 1 ? trace : nil
    }

    /// Pulls the camera back so the run's whole line fills `rect`, in view points from the top left.
    func frameTrace(in rect: CGRect) {
        guard mode == .gameOver, finishedTrace != nil, rect.width > 20, rect.height > 20, rect != framedRect else { return }
        framedRect = rect
        let bounds = trace.bounds.insetBy(dx: -8, dy: -16)
        let scale = max(bounds.width * unit / rect.width, bounds.height * unit / rect.height, 1)
        // How far the rect's centre sits from the screen's, in scene orientation (y up).
        let offset = CGPoint(x: rect.midX - size.width / 2, y: size.height / 2 - rect.midY)
        let target = CGPoint(x: bounds.midX * unit - offset.x * scale, y: bounds.midY * unit - offset.y * scale)

        isFramingTrace = true
        shakeRemaining = 0
        let duration = UIAccessibility.isReduceMotionEnabled ? 0.01 : 1.1
        let pullBack = SKAction.group([.scale(to: scale, duration: duration), .move(to: target, duration: duration)])
        pullBack.timingMode = .easeInEaseOut
        cam.run(pullBack, withKey: "frameTrace")
        // About 2.5 points wide on screen, whatever the zoom.
        traceNode.reveal(lineWidth: 2.5 * scale / unit, duration: duration)
        for node in [planetLayer, markerLayer, walls] { node.run(.fadeOut(withDuration: duration * 0.5)) }
    }

    private func handle(_ events: [WorldEvent]) {
        let live = mode == .playing
        for event in events {
            switch event {
            case let .hooked(planetID, combo):
                if live {
                    feedback?.hooked(combo: combo)
                    model?.playerHooked()
                }
                if let node = planetNodes[planetID] {
                    if live { trace.latch(node.planet) }
                    node.pulse()
                    let palette = Theme.planetPalettes[node.planet.palette]
                    tether.showTrack(around: node.planet.position, radius: world.hookDistance, color: palette.light)
                    if live, combo > 1 { popup("×\(combo)", at: world.player) }
                }
            case .launched:
                if live {
                    feedback?.launched()
                    model?.playerLaunched()
                }
                tether.hide()
            case .bumped:
                guard live else { break }
                feedback?.bumped()
                walls.bump(left: world.player.x < GameWorld.Tuning.width / 2)
            case .wallHit:
                guard live else { break }
                feedback?.wallHit()
                let x = min(max(world.player.x, 100), GameWorld.Tuning.width - 100)
                popup("LATCH ON!", at: CGPoint(x: x, y: world.player.y), color: Theme.danger)
            case let .died(cause):
                explode(cause)
            }
        }
    }

    private func renderWorld() {
        syncPlanets(force: false)
        player.position = world.player
        trail.redraw(now: clock)
        if world.isOrbiting, !world.isDead, let planet = world.hookedPlanet {
            tether.update(planet: planet, player: world.player)
        } else {
            tether.hide()
        }
        updateGuide()
        updateWalls()
        updateMarkers()
        if mode == .playing { reportProgress() }
    }

    private func updateCamera(_ dt: TimeInterval) {
        guard !isFramingTrace else { return }
        var offset = CGPoint.zero
        if shakeRemaining > 0 {
            shakeRemaining = max(0, shakeRemaining - dt)
            let strength = shakeStrength * CGFloat(shakeRemaining / 0.45)
            offset = CGPoint(x: .random(in: -strength...strength), y: .random(in: -strength...strength))
        }
        cam.position = CGPoint(x: (GameWorld.Tuning.width / 2 + offset.x) * unit,
                               y: (world.cameraCenterY + offset.y) * unit)
    }

    private func syncPlanets(force: Bool) {
        let planets = world.planets
        let signature = [planets.count, planets.first?.id ?? -1, planets.last?.id ?? -1]
        guard force || signature != planetSignature else { return }
        planetSignature = signature

        let live = Set(planets.map(\.id))
        for (id, node) in planetNodes where !live.contains(id) {
            node.removeFromParent()
            planetNodes[id] = nil
        }
        for planet in planets where planetNodes[planet.id] == nil {
            let node = PlanetNode(planet: planet)
            planetLayer.addChild(node)
            planetNodes[planet.id] = node
        }
    }

    private func updateGuide() {
        let alive = !world.isDead && mode != .gameOver && mode != .dying
        let nearest = alive && !world.isOrbiting ? world.nearestHookable() : nil
        let highlight = world.isOrbiting ? world.hookedPlanet : nearest
        if highlight?.id != highlightedID {
            if let old = highlightedID { planetNodes[old]?.setHighlighted(false) }
            if let new = highlight { planetNodes[new.id]?.setHighlighted(true) }
            highlightedID = highlight?.id
        }

        guard showsOrbitGuide || isLesson, let target = nearest else {
            guideRing.isHidden = true
            guideTargetID = nil
            return
        }
        guard guideTargetID != target.id else { return }
        guideTargetID = target.id
        let r = target.hookRadius
        guideRing.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
            .copy(dashingWithPhase: 0, lengths: [7, 9])
        guideRing.strokeColor = Theme.planetPalettes[target.palette].light.withAlphaComponent(0.4)
        guideRing.position = target.position
        guideRing.isHidden = false
        guideRing.alpha = 0
        guideRing.run(.fadeIn(withDuration: 0.15))
    }

    private func updateWalls() {
        // Bumpers are never a danger, and leaving them alone lets a bounce's flare play out.
        guard !bumpers else { return }
        guard !world.isOrbiting, !world.isDead, mode == .playing || mode == .attract else {
            walls.setDanger(left: 0, right: 0)
            return
        }
        let x = world.player.x
        let inset = GameWorld.Tuning.wallInset
        let reach: CGFloat = 80
        walls.setDanger(left: min(max(1 - (x - inset) / reach, 0), 1),
                        right: min(max(1 - (GameWorld.Tuning.width - inset - x) / reach, 0), 1))
    }

    private func updateMarkers() {
        let spacing = 100 * GameWorld.Tuning.unitsPerPoint
        let low = Int(((world.cameraBottom - 40) / spacing).rounded(.down))
        let high = Int(((world.cameraBottom + visibleHeight + 40) / spacing).rounded(.up))
        for (index, node) in markerNodes where index < low || index > high {
            node.removeFromParent()
            markerNodes[index] = nil
        }
        guard high >= 1 else { return }
        for index in max(1, low)...high where markerNodes[index] == nil {
            let node = makeLine(y: CGFloat(index) * spacing, label: "\(index * 100)", color: .white, alpha: 0.1, alignRight: false)
            markerLayer.addChild(node)
            markerNodes[index] = node
        }
    }

    private func makeLine(y: CGFloat, label text: String, color: UIColor, alpha: CGFloat, alignRight: Bool) -> SKNode {
        let node = SKNode()
        node.position = CGPoint(x: 0, y: y)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 22, y: 0))
        path.addLine(to: CGPoint(x: GameWorld.Tuning.width - 22, y: 0))
        let line = SKShapeNode(path: path.copy(dashingWithPhase: 0, lengths: [6, 6]))
        line.strokeColor = color.withAlphaComponent(alpha)
        line.lineWidth = 1
        node.addChild(line)

        let label = SKLabelNode(fontNamed: "AvenirNext-DemiBold")
        label.text = text
        label.fontSize = 10
        label.fontColor = color.withAlphaComponent(min(1, alpha * 3))
        label.horizontalAlignmentMode = alignRight ? .right : .left
        label.verticalAlignmentMode = .bottom
        label.position = CGPoint(x: alignRight ? GameWorld.Tuning.width - 22 : 22, y: 4)
        node.addChild(label)
        return node
    }

    private func reportProgress() {
        let score = world.score
        if score != reportedScore {
            reportedScore = score
            model?.scoreChanged(score)
            if !celebratedBest, bestToBeat > 0, score > bestToBeat {
                celebratedBest = true
                feedback?.newBest()
                model?.reachedNewBest()
                banner("NEW BEST")
            }
            if !isLesson {
                let visible = visible
                for egg in EasterEgg.due(at: score * eggHeightScale, shown: shownEggs) {
                    shownEggs.insert(egg)
                    eggLayer.addChild(egg.makeNode(visible: visible))
                }
            }
        }
        let combo = world.liveCombo
        if combo != reportedCombo {
            reportedCombo = combo
            model?.comboChanged(combo)
        }
    }

    // MARK: Effects

    private func explode(_ cause: DeathCause) {
        let point = world.player
        player.explode()
        tether.hide()
        guideRing.isHidden = true

        let burst = Effects.explosion()
        burst.position = point
        burst.targetNode = worldLayer
        worldLayer.addChild(burst)
        burst.run(.sequence([.wait(forDuration: 2.5), .removeFromParent()]))
        worldLayer.addChild(Effects.shockwave(at: point))

        switch mode {
        case .playing:
            mode = .dying
            feedback?.died()
            if !UIAccessibility.isReduceMotionEnabled {
                shakeRemaining = 0.45
                shakeStrength = 9
            }
            flash.removeAllActions()
            flash.alpha = 0.3
            flash.run(.fadeOut(withDuration: 0.3))
            let summary = (score: world.score, bestCombo: world.bestCombo, duration: world.time)
            let isLesson = isLesson
            run(.sequence([
                .wait(forDuration: 0.9),
                .run { [weak self] in
                    self?.mode = .gameOver
                    if isLesson {
                        self?.model?.lessonCrashed(cause)
                    } else {
                        self?.model?.runEnded(score: summary.score, bestCombo: summary.bestCombo, duration: summary.duration,
                                              trace: self?.finishedTrace)
                    }
                },
            ]), withKey: "gameOver")
        case .attract:
            demoRestartAt = clock + 1.4
        case .dying, .gameOver:
            break
        }
    }

    private func popup(_ text: String, at point: CGPoint, color: UIColor = Theme.gold) {
        let label = SKLabelNode(fontNamed: "AvenirNext-HeavyItalic")
        label.text = text
        label.fontSize = 22
        label.fontColor = color
        label.position = CGPoint(x: point.x, y: point.y + 22)
        label.zPosition = 30
        label.setScale(0.6)
        worldLayer.addChild(label)
        label.run(.sequence([
            .group([
                .scale(to: 1.1, duration: 0.18),
                .moveBy(x: 0, y: 34, duration: 0.7),
                .sequence([.wait(forDuration: 0.35), .fadeOut(withDuration: 0.35)]),
            ]),
            .removeFromParent(),
        ]))
    }

    private func banner(_ text: String) {
        let label = SKLabelNode(fontNamed: "AvenirNext-HeavyItalic")
        label.text = text
        label.fontSize = 30
        label.fontColor = Theme.gold
        label.position = CGPoint(x: 0, y: visibleHeight * 0.16)
        label.zPosition = 80
        label.alpha = 0
        label.setScale(0.7)
        screenLayer.addChild(label)
        label.run(.sequence([
            .group([.fadeIn(withDuration: 0.2), .scale(to: 1, duration: 0.25)]),
            .wait(forDuration: 1.1),
            .group([.fadeOut(withDuration: 0.4), .moveBy(x: 0, y: 20, duration: 0.4)]),
            .removeFromParent(),
        ]))
    }
}

#if DEBUG
/// Counts frames and prints a summary every three seconds: frames per second, the longest gap between
/// frames, how many gaps were a missed frame at 60 Hz, and the average time `update` took.
final class PerfProbe {
    private var last: TimeInterval?
    private var windowStart: TimeInterval = 0
    private var frames = 0
    private var worst: TimeInterval = 0
    private var missed = 0
    private var updateTotal: TimeInterval = 0

    func frame(at time: TimeInterval, updateTook: TimeInterval, scene: SKScene) {
        defer { last = time }
        guard let last else {
            windowStart = time
            return
        }
        let gap = time - last
        frames += 1
        worst = max(worst, gap)
        if gap > 1.5 / 60 { missed += 1 }
        updateTotal += updateTook
        guard time - windowStart >= 3 else { return }
        let scale = scene.view?.contentScaleFactor ?? 0
        let line = String(format: "PERF fps=%.1f worst=%.1fms missed=%d update=%.2fms size=%.0fx%.0f@%.0fx",
                          Double(frames) / (time - windowStart), worst * 1000, missed,
                          updateTotal / Double(frames) * 1000, scene.size.width, scene.size.height, scale)
        FileHandle.standardError.write(Data((line + "\n").utf8))
        windowStart = time
        frames = 0
        worst = 0
        missed = 0
        updateTotal = 0
    }
}
#endif
