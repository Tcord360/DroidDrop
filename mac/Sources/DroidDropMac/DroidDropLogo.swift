import AppKit
import SwiftUI

/// DroidDrop's droplet with two eyes: the same drawing as the phone app's icon
/// (android/app/src/main/res/drawable/ic_launcher_foreground.xml, a 108 by 108 canvas).
/// Drawn in code because MacMod's plug-in is built without the app's resources.
/// Fill it with the even-odd rule so the eyes are holes.
struct DropletShape: Shape {
    /// Where the droplet sits on the icon's canvas.
    static let bounds = CGRect(x: 34, y: 28.5, width: 40, height: 52)
    static let aspect = bounds.width / bounds.height

    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 50.6, y: 30.2))
        p.addCurve(to: CGPoint(x: 34, y: 60.5), control1: CGPoint(x: 46, y: 36.2), control2: CGPoint(x: 34, y: 48.8))
        // The round bottom, from the left side to the right (y points down, so this is "clockwise: true").
        p.addArc(center: CGPoint(x: 54, y: 60.5), radius: 20,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
        p.addCurve(to: CGPoint(x: 57.4, y: 30.2), control1: CGPoint(x: 74, y: 48.8), control2: CGPoint(x: 62, y: 36.2))
        // The rounded tip.
        p.addQuadCurve(to: CGPoint(x: 50.6, y: 30.2), control: CGPoint(x: 54, y: 26.8))
        p.closeSubpath()
        for x in [46.5, 61.5] {
            p.addEllipse(in: CGRect(x: x - 3.4, y: 59 - 3.4, width: 6.8, height: 6.8))
        }

        let box = Self.bounds
        let scale = min(rect.width / box.width, rect.height / box.height)
        return p.applying(CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -box.midX, y: -box.midY))
    }
}

/// The app's logo: the droplet on a near-black tile, as on the phone's home screen.
struct DroidDropLogo: View {
    var size: CGFloat = 34

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        DropletShape()
            .fill(Color(white: 0.94), style: FillStyle(eoFill: true))
            .aspectRatio(DropletShape.aspect, contentMode: .fit)
            .frame(height: size * 0.62)
            .frame(width: size, height: size)
            .background(tile.fill(Color(white: 0.11)))
            // Keeps the tile's edge visible on a dark panel.
            .overlay(tile.strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            .accessibilityHidden(true)
    }

    /// The droplet for the menu bar; macOS colors it to match the bar.
    static let menuBarImage: NSImage = {
        let height: CGFloat = 16
        let image = NSImage(size: NSSize(width: ceil(height * DropletShape.aspect), height: height),
                            flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(DropletShape().path(in: rect).cgPath)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "DroidDrop"
        return image
    }()
}
