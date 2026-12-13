import AppKit
import KairoCore
import SwiftUI

/// The user's own logo files: `<AppSupport>/logos/<tab id>.(png|pdf|svg|jpg|jpeg|icns)`. Read once per launch;
/// a missing folder costs one directory listing.
@MainActor
enum LogoStore {
    static let extensions = ["png", "pdf", "svg", "jpg", "jpeg", "icns"]
    static var folder: URL = PetPaths.default().root.appendingPathComponent("logos", isDirectory: true)
    private static var cache: [String: NSImage]?

    static func image(for id: String) -> NSImage? {
        if cache == nil { cache = load(from: folder) }
        return cache?[id.lowercased()]
    }

    private static let bundled: [String: NSImage] = {
        guard let logos = PetResources.resourcesDir?.appendingPathComponent("logos") else { return [:] }
        return load(from: logos)
    }()

    static func resolved(_ id: String, scheme: ColorScheme) -> NSImage? {
        let name = id.lowercased()
        let variant = name + (scheme == .dark ? "-dark" : "-light")
        return image(for: variant) ?? image(for: name) ?? bundled[variant] ?? bundled[name]
    }

    static func reload() { cache = nil }

    private static func load(from folder: URL) -> [String: NSImage] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [:] }
        var out: [String: NSImage] = [:]
        for url in files where extensions.contains(url.pathExtension.lowercased()) {
            let key = url.deletingPathExtension().lastPathComponent.lowercased()
            if out[key] == nil, let img = NSImage(contentsOf: url), img.isValid { out[key] = img }
        }
        return out
    }
}

/// Keep each mark in its original colours. Selection belongs to the button behind it.
struct TabIcon: View {
    let tab: PanelTab
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = Color(hex: tab.accent)
        Group {
            if let logo = LogoStore.resolved(tab.id, scheme: scheme) {
                Image(nsImage: logo).renderingMode(.original).resizable().interpolation(.high).scaledToFit()
            } else if tab.id == "pomodoro" {
                TomatoGlyph(fill: accent, leaf: .green)
            } else if let symbol = tab.symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.84, weight: .medium))
                    .foregroundStyle(tab.id == "overview" ? Color.primary : accent)
            } else {
                Text(tab.badge).font(.system(size: size * 0.64, weight: .bold)).foregroundStyle(accent)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension View {
    func panelGroup() -> some View {
        background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Shared hover and press feedback for the tab strip, account list and footer.
struct PanelButtonStyle: ButtonStyle {
    var selected = false
    var footer = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: footer ? 32 : nil, height: footer ? 28 : nil)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.15 : selected ? 0.10 : hovering ? 0.06 : 0))
            }
            .onHover { hovering = $0 }
    }
}

/// An original tomato: a round body, a short stem and two leaves. Drawn here, no external art.
struct TomatoGlyph: View {
    var fill: Color
    var leaf: Color

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                Ellipse().fill(fill)
                    .frame(width: w * 0.92, height: h * 0.78)
                    .position(x: w / 2, y: h * 0.58)
                Path { p in
                    // Two leaves fanning out from the top of the fruit.
                    p.move(to: CGPoint(x: w * 0.5, y: h * 0.24))
                    p.addQuadCurve(to: CGPoint(x: w * 0.18, y: h * 0.16), control: CGPoint(x: w * 0.3, y: h * 0.32))
                    p.addQuadCurve(to: CGPoint(x: w * 0.5, y: h * 0.24), control: CGPoint(x: w * 0.36, y: h * 0.1))
                    p.move(to: CGPoint(x: w * 0.5, y: h * 0.24))
                    p.addQuadCurve(to: CGPoint(x: w * 0.82, y: h * 0.16), control: CGPoint(x: w * 0.7, y: h * 0.32))
                    p.addQuadCurve(to: CGPoint(x: w * 0.5, y: h * 0.24), control: CGPoint(x: w * 0.64, y: h * 0.1))
                }
                .fill(leaf)
                Capsule().fill(leaf)
                    .frame(width: w * 0.08, height: h * 0.16)
                    .position(x: w * 0.5, y: h * 0.12)
            }
        }
    }
}

/// The detail meter and its notch both measure remaining quota, matching the adjacent “% left” label.
struct PaceMeter: View {
    let used: Double
    let pace: Pace?
    let color: Color
    var height: CGFloat = 6
    var dimmed = false

    /// Where an even pace would be, in percent used: a deficit is that many points ahead of it, a reserve behind.
    static func evenPace(used: Double?, pace: Pace?) -> Double? {
        guard let used, let pace else { return nil }
        let even = pace.kind == .deficit ? used - Double(pace.percent) : used + Double(pace.percent)
        return min(100, max(0, even))
    }

    static func remainingFraction(used: Double) -> CGFloat {
        CGFloat(min(100, max(0, 100 - used)) / 100)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let fill = Self.remainingFraction(used: used)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10)).frame(height: height)
                Capsule().fill(color).frame(width: w * fill, height: height)
                if let even = Self.evenPace(used: used, pace: pace) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary.opacity(0.85))
                        .frame(width: 2, height: height + 4)
                        .offset(x: min(max(w * Self.remainingFraction(used: even) - 1, 0), w - 2))
                        .help("Even pace: \(Int((100 - even).rounded()))% left")
                }
            }
            .frame(height: geo.size.height)
        }
        .frame(height: height + 4)
        .opacity(dimmed ? 0.65 : 1)
        .accessibilityHidden(true)
    }
}
