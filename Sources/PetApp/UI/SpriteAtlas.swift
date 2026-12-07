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

    static func load(from descriptor: URL) throws -> (name: String, frames: [PetAnimState: [SpriteFrame]]) {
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
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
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
                      let crop = image.cropping(to: CGRect(x: column * cellWidth, y: animation.row * cellHeight,
                                                           width: cellWidth, height: cellHeight)) else {
                    throw LoadError.invalidAnimation(state.rawValue)
                }
                let frame = SpriteFrame(image: crop)
                guard frame.opaqueUnitBounds != nil else { throw LoadError.invalidAnimation(state.rawValue) }
                return frame
            }
        }
        return (name, frames)
    }
}
