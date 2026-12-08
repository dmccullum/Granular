import Foundation
import Metal
import Testing
@testable import GranularCore

private let width = 64
private let height = 48

/// A BGRA float frame whose every pixel differs, brighter toward the top row.
private func bgraFrame(rowBytes: Int) -> [Float] {
    var pixels = [Float](repeating: 0, count: rowBytes / 4 * height)
    for y in 0 ..< height {
        for x in 0 ..< width {
            let i = y * rowBytes / 4 + x * 4
            pixels[i + 0] = Float(x) / Float(width)            // B
            pixels[i + 1] = 0.3                               // G
            pixels[i + 2] = 1 - Float(y) / Float(height)      // R, 1 at the top row
            pixels[i + 3] = 1                                 // A
        }
    }
    return pixels
}

private func recipe(_ id: String) -> FilmRecipe {
    FilmRecipe.builtIns.first { $0.id == id }!
}

private func runOnGPU(_ input: [Float], rowBytes: Int, settings: HostEffectSettings) throws -> [Float] {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let queue = try #require(device.makeCommandQueue())
    let source = try #require(device.makeBuffer(bytes: input, length: input.count * 4, options: .storageModeShared))
    let destination = try #require(device.makeBuffer(length: input.count * 4, options: .storageModeShared))
    try HostFrameRenderer().render(
        source: source, sourceRowBytes: rowBytes, destination: destination, destinationRowBytes: rowBytes,
        width: width, height: height, queue: queue, settings: settings
    )
    let done = try #require(queue.makeCommandBuffer())
    done.commit()
    done.waitUntilCompleted()
    return Array(UnsafeBufferPointer(start: destination.contents().assumingMemoryBound(to: Float.self), count: input.count))
}

private func runOnCPU(_ input: [Float], rowBytes: Int, format: HostPixelFormat, settings: HostEffectSettings) throws -> [Float] {
    var output = [Float](repeating: -1, count: input.count)
    try input.withUnsafeBytes { source in
        try output.withUnsafeMutableBytes { destination in
            try HostFrameRenderer().render(
                source: source.baseAddress!, sourceRowBytes: rowBytes,
                destination: destination.baseAddress!, destinationRowBytes: rowBytes,
                width: width, height: height, format: format, settings: settings
            )
        }
    }
    return output
}

private func largestDifference(_ a: [Float], _ b: [Float], rowBytes: Int) -> Float {
    var largest: Float = 0
    for y in 0 ..< height {
        for x in 0 ..< width * 4 {
            let i = y * rowBytes / 4 + x
            largest = max(largest, abs(a[i] - b[i]))
        }
    }
    return largest
}

@Test func hostFramesPassThroughUntouchedWithNoEffects() throws {
    let rowBytes = width * 16
    let input = bgraFrame(rowBytes: rowBytes)
    let settings = HostEffectSettings(recipe: recipe("raw"))
    #expect(largestDifference(try runOnGPU(input, rowBytes: rowBytes, settings: settings), input, rowBytes: rowBytes) < 0.002)
    #expect(largestDifference(try runOnCPU(input, rowBytes: rowBytes, format: .bgraFloat, settings: settings), input,
                              rowBytes: rowBytes) < 0.002)

    // After Effects' ARGB order: the same frame with alpha moved first.
    var argb = input
    for i in stride(from: 0, to: input.count, by: 4) {
        argb[i] = input[i + 3]; argb[i + 1] = input[i + 2]; argb[i + 2] = input[i + 1]; argb[i + 3] = input[i]
    }
    #expect(largestDifference(try runOnCPU(argb, rowBytes: rowBytes, format: .argbFloat, settings: settings), argb,
                              rowBytes: rowBytes) < 0.002)
}

@Test func gpuAndCPUFramesAgreeWithAnOffCenterLook() throws {
    // Padded rows, as hosts often allocate them.
    let rowBytes = width * 16 + 256
    let input = bgraFrame(rowBytes: rowBytes)
    var look = recipe("classic-35")
    look.lightShaping.amountStops = 1
    look.lightShaping.centerX = 0.2
    look.lightShaping.centerY = 0.8
    var settings = HostEffectSettings(recipe: look)
    settings.frame = 12
    let gpu = try runOnGPU(input, rowBytes: rowBytes, settings: settings)
    let cpu = try runOnCPU(input, rowBytes: rowBytes, format: .bgraFloat, settings: settings)
    #expect(largestDifference(gpu, cpu, rowBytes: rowBytes) < 0.01)
    // The look did something, so agreement means something.
    #expect(largestDifference(gpu, input, rowBytes: rowBytes) > 0.05)
}

@Test func strengthsScaleTheRecipe() {
    var settings = HostEffectSettings(recipe: recipe("extra-35"))
    settings.grain = 0
    settings.halation = 2
    settings.seedOffset = 3
    let adjusted = settings.adjustedRecipe
    #expect(adjusted.grain.amount == 0)
    #expect(adjusted.halation.amount == recipe("extra-35").halation.amount * 2)
    #expect(adjusted.grain.seed == recipe("extra-35").grain.seed &+ 3)
}

/// GPU time for one 4K frame through the host path. Set GRANULAR_RENDER_BUDGET.
@Test(.enabled(if: ProcessInfo.processInfo.environment["GRANULAR_RENDER_BUDGET"] != nil))
func hostRenderBudgetAt4K() throws {
    let w = 3840, h = 2160, rowBytes = w * 16
    let device = try #require(MTLCreateSystemDefaultDevice())
    let queue = try #require(device.makeCommandQueue())
    let renderer = try HostFrameRenderer()
    let sources = try (0 ..< 3).map { index in
        let buffer = try #require(device.makeBuffer(length: rowBytes * h, options: .storageModePrivate))
        // Distinct content per buffer, so nothing is reused between frames.
        let fill = try #require(queue.makeCommandBuffer())
        let blit = try #require(fill.makeBlitCommandEncoder())
        blit.fill(buffer: buffer, range: 0 ..< buffer.length, value: UInt8(40 + index * 30))
        blit.endEncoding()
        fill.commit()
        return buffer
    }
    let destination = try #require(device.makeBuffer(length: rowBytes * h, options: .storageModePrivate))
    for id in ["clean-120", "classic-35", "soft-16"] {
        var settings = HostEffectSettings(recipe: recipe(id))
        let frames = 60
        try renderer.render(source: sources[0], sourceRowBytes: rowBytes, destination: destination,
                            destinationRowBytes: rowBytes, width: w, height: h, queue: queue, settings: settings)
        let warm = try #require(queue.makeCommandBuffer()); warm.commit(); warm.waitUntilCompleted()
        let started = Date()
        for frame in 0 ..< frames {
            settings.frame = UInt64(frame)
            try renderer.render(source: sources[frame % 3], sourceRowBytes: rowBytes, destination: destination,
                                destinationRowBytes: rowBytes, width: w, height: h, queue: queue, settings: settings)
        }
        let done = try #require(queue.makeCommandBuffer()); done.commit(); done.waitUntilCompleted()
        let perFrame = Date().timeIntervalSince(started) / Double(frames) * 1000
        print(String(format: "HOST 4K %@: %.1f ms/frame", id, perFrame))
    }
}
