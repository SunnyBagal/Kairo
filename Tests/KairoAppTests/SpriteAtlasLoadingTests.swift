// Wrap-up item 1: the configured sprite atlas never blocks launch. Written by Bunny (t2w) at Sunny's request.
import AppKit
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import KairoApp

@Suite(.serialized) @MainActor struct SpriteAtlasLoadingTests {
    @Test func missingAtlasDescriptorKeepsTheBuiltInDragon() async throws {
        let dir = try TempDir()
        let missing = dir.url.appendingPathComponent("does-not-exist/sprite-atlas.json")

        let result = await SpriteAtlasLoader.load(descriptor: missing, timeout: 3)
        guard case .notConfigured = result else { Issue.record("expected notConfigured, got \(result)"); return }

        let pet = makePet(atlas: missing)
        pet.loadAtlas()
        await pet.atlasLoadFinished()
        #expect(pet.spriteStatus == .builtin)
        #expect(pet.spriteStatus.line == "built-in dragon")
        #expect(pet.animator.library.skinName == nil)
    }

    @Test func atlasWhoseImagePathDoesNotExistFailsWithAReasonAndKeepsTheBuiltInDragon() async throws {
        let dir = try TempDir()
        let descriptor = dir.url.appendingPathComponent("sprite-atlas.json")
        try atlasJSON(image: "nowhere/missing-sheet.png").write(to: descriptor, atomically: true, encoding: .utf8)

        let pet = makePet(atlas: descriptor)
        let before = pet.animator.currentFrame?.image
        pet.loadAtlas()
        await pet.atlasLoadFinished()
        #expect(pet.spriteStatus.state == .failed)
        #expect(pet.spriteStatus.skin == "builtin")
        #expect(pet.spriteStatus.reason == "sprite-atlas.json: image not readable")
        #expect(pet.spriteStatus.line == "built-in dragon (sprite-atlas.json: image not readable)")
        #expect(pet.animator.library.skinName == nil)
        #expect(pet.animator.currentFrame?.image === before)
        // No path or file contents leak into the status.
        #expect(!(pet.spriteStatus.reason ?? "").contains(dir.url.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func hangingAtlasPathTimesOutWithoutBlockingTheMainThread() async throws {
        let dir = try TempDir()
        let descriptor = dir.url.appendingPathComponent("sprite-atlas.json")
        // A read that hangs like a dead network volume: it blocks a real background thread until released.
        // (A FIFO does not do this on macOS: Foundation and ImageIO refuse it at once; see the next test.)
        let gate = DispatchSemaphore(value: 0)
        let entered = Flag()
        defer { gate.signal() }

        let pet = makePet(atlas: descriptor)
        pet.atlasTimeout = 0.5
        pet.atlasReader = { _ in
            entered.set()
            gate.wait()
            return .loaded(name: "Late skin", frames: [:])
        }
        let builtIn = pet.animator.currentFrame?.image

        // Starting the load returns at once: the built-in dragon is already showing.
        let clock = ContinuousClock()
        let t0 = clock.now
        pet.loadAtlas()
        #expect(t0.duration(to: clock.now) < .milliseconds(50))
        #expect(pet.spriteStatus.state == .loading)
        #expect(pet.animator.currentFrame?.image === builtIn)

        // The main actor keeps running while the read hangs. Count gaps between wakes, not a fixed
        // number of ticks: other @MainActor suites share this actor and can miss a 300 ms quota.
        let gaps = GapList()
        let probe = Task { @MainActor in
            var last = ContinuousClock().now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(20))
                if Task.isCancelled { break }
                let now = ContinuousClock().now
                gaps.add(last.duration(to: now))
                last = now
            }
        }
        let deadline = ContinuousClock().now.advanced(by: .seconds(2))
        while gaps.count < 3 && ContinuousClock().now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        probe.cancel()
        #expect(gaps.count >= 3)
        #expect(entered.isSet)  // the reader really started and is blocked

        let t1 = clock.now
        await pet.atlasLoadFinished()
        #expect(t1.duration(to: clock.now) < .seconds(2))
        #expect(pet.spriteStatus.state == .timedOut)
        #expect(pet.spriteStatus.reason?.hasPrefix("sprite atlas did not load within") == true)
        #expect(pet.animator.library.skinName == nil)
        #expect(pet.animator.currentFrame?.image === builtIn)

        // Sunny (v0.2.2): a skin that arrives after the timeout still replaces the built-in dragon.
        gate.signal()
        try await Task.sleep(for: .milliseconds(200))
        #expect(pet.spriteStatus.state == .loaded)
        #expect(pet.animator.library.skinName == "Late skin")
    }

    @Test func fifoAtlasPathFailsFastWithAReason() async throws {
        let dir = try TempDir()
        let fifo = dir.url.appendingPathComponent("sprite-atlas.json")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let pet = makePet(atlas: fifo)
        let clock = ContinuousClock()
        let t0 = clock.now
        pet.loadAtlas()
        await pet.atlasLoadFinished()
        #expect(t0.duration(to: clock.now) < .seconds(2))
        #expect(pet.spriteStatus.state == .failed)
        #expect(pet.spriteStatus.reason?.hasPrefix("sprite-atlas.json: ") == true)
        #expect(pet.animator.library.skinName == nil)
    }

    @Test func defaultTimeoutIsThreeSeconds() {
        #expect(SpriteAtlasLoader.defaultTimeout == 3)
        #expect(SpriteSkinStatus.timedOut(3).reason == "sprite atlas did not load within 3 s")
    }

    @Test func validAtlasIsSwappedInAfterLaunch() async throws {
        let dir = try TempDir()
        try writeSheet(to: dir.url.appendingPathComponent("sheet.png"), columns: 2, rows: 6, cell: 32)
        let descriptor = dir.url.appendingPathComponent("sprite-atlas.json")
        try atlasJSON(image: "sheet.png").write(to: descriptor, atomically: true, encoding: .utf8)

        let pet = makePet(atlas: descriptor)
        #expect(pet.animator.library.skinName == nil)  // built-in first
        pet.loadAtlas()
        await pet.atlasLoadFinished()
        #expect(pet.spriteStatus == .loaded("Test skin"))
        #expect(pet.spriteStatus.line == "sprite atlas Test skin")
        #expect(pet.animator.library.skinName == "Test skin")
        #expect(pet.animator.library.frames(for: .idle).count == 2)
    }

    @Test func statusEncodesForPetStatus() throws {
        let json = String(decoding: try JSONEncoder().encode(SpriteSkinStatus.failed("x: image not readable")), as: UTF8.self)
        #expect(json.contains(#""skin":"builtin""#) && json.contains(#""state":"failed""#) && json.contains(#""reason":"x: image not readable""#))
    }

    // MARK: Helpers

    private func makePet(atlas: URL) -> PetController {
        _ = NSApplication.shared
        let suite = "com.kairo.tests.atlas"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let pet = PetController(defaults: defaults, atlasDescriptor: atlas)
        pet.sound.isMuted = true
        return pet
    }

    private func atlasJSON(image: String) -> String {
        let anims = ["idle", "alert", "roar", "celebrate", "sleep", "wake"].enumerated()
            .map { #""\#($0.element)":{"row":\#($0.offset),"frames":[0,1]}"# }.joined(separator: ",")
        return #"{"name":"Test skin","image":"\#(image)","columns":2,"rows":6,"animations":{\#(anims)}}"#
    }

    /// A synthetic sheet: every cell has an opaque square, so every frame has opaque bounds.
    private func writeSheet(to url: URL, columns: Int, rows: Int, cell: Int) throws {
        let ctx = try #require(CGContext(data: nil, width: columns * cell, height: rows * cell, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1))
        for r in 0..<rows { for c in 0..<columns {
            ctx.fill(CGRect(x: c * cell + 8, y: r * cell + 8, width: cell - 16, height: cell - 16))
        } }
        let image = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

}

@MainActor private final class GapList {
    private(set) var gaps: [Duration] = []
    var count: Int { gaps.count }
    func add(_ gap: Duration) { gaps.append(gap) }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

private struct TempDir {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("kairo-atlas-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
