import AppKit
import QuartzCore

enum PageTurn {
    static let sound: NSSound? = {
        guard let url = Bundle.main.url(forResource: "Page", withExtension: "wav") else { return nil }
        let s = NSSound(contentsOf: url, byReference: false)
        s?.volume = 0.48
        return s
    }()
    static let duration: CFTimeInterval = 0.65

    static func play(_ window: NSWindow, completion: @escaping () -> Void) {
        guard window.isVisible, let host = window.contentView, let layer = host.layer else {
            completion()
            return
        }
        #if !TESTING
            if window.isKeyWindow || !NSApp.isActive && window.isMainWindow {
                sound?.stop()
                sound?.play()
            }
        #endif
        let inset = PageLayout.side + PageLayout.border
        let top = PageLayout.top + PageLayout.border
        let bottom = PageLayout.bottom + PageLayout.border
        let width = host.bounds.width - 2 * inset
        let height = host.bounds.height - top - bottom
        let rect = CGRect(x: inset, y: host.isFlipped ? top : bottom, width: width, height: height)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, width > 0, height > 0,
            let bitmap = host.bitmapImageRepForCachingDisplay(in: rect)
        else {
            completion()
            return
        }
        // Turn a frozen copy of the outgoing page over a blank sheet. The model
        // stays on the old round until Core Animation finishes the turn.
        host.cacheDisplay(in: rect, to: bitmap)
        let dark = host.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let paper = dark ? NSColor.black : NSColor(srgbRed: 0.991, green: 0.982, blue: 0.977, alpha: 1)
        let backing = CALayer()
        backing.name = "turn"
        backing.frame = CGRect(x: inset, y: layer.isGeometryFlipped ? top : bottom, width: width, height: height)
        backing.masksToBounds = true
        backing.backgroundColor = paper.cgColor
        backing.zPosition = 100
        // The printed side stays at full size until the moving fold passes over it.
        let front = CALayer()
        front.frame = backing.bounds
        front.contents = bitmap.cgImage
        backing.addSublayer(front)

        let clip = CALayer()
        clip.backgroundColor = NSColor.black.cgColor
        front.mask = clip
        let fold = CAGradientLayer()
        fold.startPoint = CGPoint(x: 0, y: 0.5)
        fold.endPoint = CGPoint(x: 1, y: 0.5)
        // A bright ridge and narrow falloff at the bend give the reverse side depth.
        let tones: [CGFloat] = dark
            ? [0.16, 0.11, 0.095, 0.15, 0.24, 0.12, 0.035]
            : [0.86, 0.95, 0.985, 1, 0.96, 0.84, 0.70]
        fold.colors = tones.map { CGColor(gray: $0, alpha: 1) }
        fold.locations = [0, 0.05, 0.35, 0.69, 0.87, 0.96, 1]
        fold.shadowOffset = CGSize(width: 3, height: 0)
        fold.shadowColor = (dark ? NSColor.lightGray : NSColor.black).cgColor
        backing.addSublayer(fold)

        // Anchor both layers at the crease. A small tilt lets the lower corner lead.
        for surface in [clip, fold] {
            surface.anchorPoint = CGPoint(x: 1, y: 0.5)
            surface.position = CGPoint(x: width, y: height / 2)
            surface.bounds = backing.bounds
        }
        fold.shadowPath = CGPath(rect: fold.bounds, transform: nil)
        let frames = (0...80).map { Motion(time: CGFloat($0) / 80) }
        func transform(_ frame: Motion, reverse: Bool) -> NSValue {
            var m = CATransform3DIdentity
            m.m11 = reverse ? max(0.0001, frame.progress * 0.92) : 1
            m.m21 = (layer.isGeometryFlipped ? -1 : 1) * frame.tilt * width / height
            m.m41 = -width * frame.progress
            return NSValue(caTransform3D: m)
        }
        func animate(_ target: CALayer, _ path: String, _ values: [Any], key: String) {
            let animation = CAKeyframeAnimation(keyPath: path)
            animation.duration = duration
            animation.values = values
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            animation.isRemovedOnCompletion = false
            animation.fillMode = .forwards
            target.add(animation, forKey: key)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock {
            completion()
            DispatchQueue.main.async {
                host.layoutSubtreeIfNeeded()
                backing.removeFromSuperlayer()
            }
        }
        layer.addSublayer(backing)
        animate(clip, "transform", frames.map { transform($0, reverse: false) }, key: "reveal")
        animate(fold, "transform", frames.map { transform($0, reverse: true) }, key: "flip")
        animate(fold, "shadowRadius", frames.map { 3 + 16 * $0.lift }, key: "softness")
        animate(fold, "shadowOpacity", frames.map { (dark ? 0.21 : 0.34) * $0.lift }, key: "shade")
        CATransaction.commit()
    }

    struct Motion {
        let progress: CGFloat
        let lift: CGFloat
        let tilt: CGFloat

        init(time: CGFloat) {
            // Zero speed at both ends, with a longer, gentler settling phase.
            let phase = (1 - cos(.pi * time)) / 2
            progress = phase + 0.24 * phase * (1 - phase)
            lift = 4 * progress * (1 - progress)
            tilt = 0.095 * lift * (1 - progress)
        }
    }
}
