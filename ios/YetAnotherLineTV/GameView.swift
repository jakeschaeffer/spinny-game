import SpriteKit
import SwiftUI

/// The game's SpriteKit view. SwiftUI's `SpriteView` doesn't let the drawing resolution be set, and on
/// an older Apple TV drawing the game at 4K is what costs frames.
struct GameView: UIViewRepresentable {
    let scene: GameScene

    func makeUIView(context: Context) -> ScaledSKView {
        let view = ScaledSKView()
        view.renderScale = GameView.renderScale
        view.preferredFramesPerSecond = 60
        view.isUserInteractionEnabled = false
        view.presentScene(scene)
        return view
    }

    func updateUIView(_ view: ScaledSKView, context: Context) {}

    /// Pixels per point to draw at. 1 is 1080p.
    static var renderScale: CGFloat {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-scale"), arguments.indices.contains(index + 1),
           let scale = Double(arguments[index + 1]) {
            return CGFloat(scale)
        }
        #endif
        return UIScreen.main.scale
    }
}

/// An `SKView` that keeps its own drawing scale: UIKit resets it to the screen's when the view joins a window.
final class ScaledSKView: SKView {
    var renderScale: CGFloat = 1 {
        didSet { contentScaleFactor = renderScale }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        contentScaleFactor = renderScale
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if contentScaleFactor != renderScale { contentScaleFactor = renderScale }
    }
}
