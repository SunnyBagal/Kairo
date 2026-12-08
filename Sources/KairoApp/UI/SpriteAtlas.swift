import CoreGraphics
import Foundation
import ImageIO

/// A personal skin references an existing local image. Frames are sliced in memory.
struct SpriteAtlas: Decodable {
    struct Animation: Decodable {
        let row: Int
        let frames: [Int]
    }

    let name: String
    let image: String
    let columns: Int
    let rows: Int
    let animations: [String: Animation]

    enum LoadError: Error {
        case invalidGrid
        case unreadableImage
        case invalidAnimation(String)
    }

    /// `left` and `right` are optional move rows. A missing key is fine. A present key that does not
    /// slice to opaque frames fails the atlas, same as a required state, so the built-in dragon stays.
    static func load(from descriptor: URL) throws -> (name: String, frames: [PetAnimState: [SpriteFrame]], moves: [String: [SpriteFrame]]) {
        let atlas = try JSONDecoder().decode(Self.self, from: Data(contentsOf: descriptor))
        let name = atlas.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64, !atlas.image.isEmpty,
              (1...64).contains(atlas.columns), (1...64).contains(atlas.rows) else {
            throw LoadError.invalidGrid
        }

        let path = (atlas.image as NSString).expandingTildeInPath
        let imageURL = URL(fileURLWithPath: path, relativeTo: descriptor.deletingLastPathComponent())
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height),
              // Decode once, here on the loader's queue; the cells below copy out of this one bitmap.
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            throw LoadError.unreadableImage
        }
        guard width.isMultiple(of: atlas.columns), height.isMultiple(of: atlas.rows) else {
            throw LoadError.invalidGrid
        }

        let cellWidth = width / atlas.columns
        let cellHeight = height / atlas.rows
        var frames: [PetAnimState: [SpriteFrame]] = [:]
        for state in PetAnimState.allCases {
            guard let animation = atlas.animations[state.rawValue], (0..<atlas.rows).contains(animation.row),
                  (1...64).contains(animation.frames.count) else { throw LoadError.invalidAnimation(state.rawValue) }
            frames[state] = try animation.frames.map { column in
                guard (0..<atlas.columns).contains(column),
                      let crop = ownedCell(of: image, x: column * cellWidth, y: animation.row * cellHeight,
                                                     width: cellWidth, height: cellHeight) else {
                    throw LoadError.invalidAnimation(state.rawValue)
                }
                let frame = SpriteFrame(image: crop)
                guard frame.opaqueUnitBounds != nil else { throw LoadError.invalidAnimation(state.rawValue) }
                return frame
            }
        }
        var moves: [String: [SpriteFrame]] = [:]
        for key in ["left", "right"] {
            guard let animation = atlas.animations[key] else { continue }
            guard (0..<atlas.rows).contains(animation.row), (1...64).contains(animation.frames.count) else {
                throw LoadError.invalidAnimation(key)
            }
            moves[key] = try animation.frames.map { column in
                guard (0..<atlas.columns).contains(column),
                      let crop = ownedCell(of: image, x: column * cellWidth, y: animation.row * cellHeight,
                                                     width: cellWidth, height: cellHeight) else {
                    throw LoadError.invalidAnimation(key)
                }
                let frame = SpriteFrame(image: crop)
                guard frame.opaqueUnitBounds != nil else { throw LoadError.invalidAnimation(key) }
                return frame
            }
        }
        return (name, frames, moves)
    }

    /// One cell as its own small bitmap. A plain `cropping(to:)` keeps a reference to the whole sheet, and
    /// once drawn each such crop held its own decoded copy of the full sheet: measured 16 x 11 MB of Image IO
    /// for a 1536x1872 sheet. Copying each cell out (~0.15 MB) lets the sheet go after loading.
    static func ownedCell(of sheet: CGImage, x: Int, y: Int, width: Int, height: Int) -> CGImage? {
        guard let crop = sheet.cropping(to: CGRect(x: x, y: y, width: width, height: height)),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}


// MARK: - Non-blocking loading (wrap-up item 1)

/// What `pet status` reports about the pet's art. Encodes as
/// {"skin":"builtin"|"atlas","state":"builtin"|"loading"|"loaded"|"failed"|"timedOut","name":..,"reason":..}.
struct SpriteSkinStatus: Codable, Sendable, Equatable {
    enum State: String, Codable, Sendable { case builtin, loading, loaded, failed, timedOut }
    var skin: String
    var state: State
    var name: String?
    var reason: String?

    static let builtin = SpriteSkinStatus(skin: "builtin", state: .builtin, name: nil, reason: nil)
    static let loading = SpriteSkinStatus(skin: "builtin", state: .loading, name: nil, reason: nil)
    static func loaded(_ name: String) -> SpriteSkinStatus { .init(skin: "atlas", state: .loaded, name: name, reason: nil) }
    static func failed(_ reason: String) -> SpriteSkinStatus { .init(skin: "builtin", state: .failed, name: nil, reason: reason) }
    static func timedOut(_ seconds: TimeInterval) -> SpriteSkinStatus {
        .init(skin: "builtin", state: .timedOut, name: nil,
              reason: "sprite atlas did not load within \(Int(seconds.rounded())) s")
    }

    /// One line for `pet status`.
    var line: String {
        switch state {
        case .builtin: "built-in dragon"
        case .loading: "built-in dragon (sprite atlas loading)"
        case .loaded: "sprite atlas \(name ?? "")"
        case .failed, .timedOut: "built-in dragon (\(reason ?? "sprite atlas failed"))"
        }
    }
}

enum SpriteAtlasResult: Sendable {
    /// No sprite-atlas.json: the built-in dragon is the configured art.
    case notConfigured
    case loaded(name: String, frames: [PetAnimState: [SpriteFrame]])
    case failed(String)
    case timedOut
}

/// Loads a configured atlas on a background queue, racing a timeout. Everything that touches the file
/// system (even the existence check, which can hang on a dead mount or a FIFO) runs off the main thread.
/// The first of {result, timeout} wins; a result that arrives after the timeout is dropped. A read that
/// never returns keeps one background thread blocked; it never holds the main thread or the UI.
enum SpriteAtlasLoader {
    static let defaultTimeout: TimeInterval = 3

    /// `read` is the blocking file work (default `loadNow`); tests inject a reader that hangs.
    /// `late` gets the real result when the read finishes after the timeout (a slow disk, or a macOS
    /// privacy prompt that was answered late), so the skin can still replace the built-in dragon.
    static func load(descriptor: URL, timeout: TimeInterval = defaultTimeout,
                     read: @escaping @Sendable (URL) -> SpriteAtlasResult = SpriteAtlasLoader.loadNow,
                     late: (@Sendable (SpriteAtlasResult) -> Void)? = nil) async -> SpriteAtlasResult {
        await withCheckedContinuation { (cont: CheckedContinuation<SpriteAtlasResult, Never>) in
            let once = ResumeOnce(cont)
            DispatchQueue.global(qos: .userInitiated).async {
                let result = read(descriptor)
                if !once.resume(result) { late?(result) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                once.resume(.timedOut)
            }
        }
    }

    /// Blocking; only ever called on a background queue.
    @Sendable static func loadNow(_ descriptor: URL) -> SpriteAtlasResult {
        guard FileManager.default.fileExists(atPath: descriptor.path) else { return .notConfigured }
        do {
            let atlas = try SpriteAtlas.load(from: descriptor)
            // Move rows ride along here so PetController can keep calling atlas(name:frames:).
            SpriteLibrary.storeMoves(name: atlas.name, moves: atlas.moves)
            return .loaded(name: atlas.name, frames: atlas.frames)
        } catch {
            return .failed(reason(error, descriptor: descriptor))
        }
    }

    /// Short and safe for `pet status`: file basenames only, never contents or full paths.
    static func reason(_ error: Error, descriptor: URL) -> String {
        let file = descriptor.lastPathComponent
        switch error {
        case SpriteAtlas.LoadError.invalidGrid: return "\(file): invalid grid or name"
        case SpriteAtlas.LoadError.unreadableImage: return "\(file): image not readable"
        case SpriteAtlas.LoadError.invalidAnimation(let s): return "\(file): animation '\(s)' is invalid"
        case is DecodingError: return "\(file): not a valid sprite atlas description"
        default:
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError { return "\(file): no permission to read" }
            return "\(file): could not be read"
        }
    }
}

/// Resumes a continuation exactly once from whichever queue gets there first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<SpriteAtlasResult, Never>?
    init(_ c: CheckedContinuation<SpriteAtlasResult, Never>) { cont = c }
    /// false if the continuation was already resumed (the other side got there first).
    @discardableResult
    func resume(_ r: SpriteAtlasResult) -> Bool {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(returning: r)
        return c != nil
    }
}
