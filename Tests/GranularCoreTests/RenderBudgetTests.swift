import CoreImage
import CoreVideo
import Foundation
import Metal
import Testing
@testable import GranularCore

/// How long one video frame takes to render on this Mac, with no decoding or
/// encoding, as a host app's effect would. Set GRANULAR_RENDER_BUDGET to run.
@Test(.enabled(if: ProcessInfo.processInfo.environment["GRANULAR_RENDER_BUDGET"] != nil))
func renderBudgetPerFrame() throws {
    let renderer = try FilmRenderer()
    let device = try #require(MTLCreateSystemDefaultDevice())
    let context = CIContext(mtlDevice: device, options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
        .workingFormat: CIFormat.RGBAh,
        .cacheIntermediates: false
    ])
    var everything = FilmRecipe.builtIns.first { $0.name == "Extra 35" }!
    everything.name = "Everything"
    everything.tone.isEnabled = true
    everything.tone.contrast = 0.2
    everything.lightShaping.isEnabled = true
    everything.lightShaping.amountStops = 0.5
    everything.lensBlur.isEnabled = true
    everything.lensBlur.amount = 0.5
    everything.diffusion.isEnabled = true
    everything.diffusion.amount = 1
    everything.halation.isEnabled = true
    everything.halation.amount = 1
    everything.landscapeGlow.isEnabled = true
    everything.landscapeGlow.amount = 0.5
    everything.grain.isEnabled = true
    everything.grain.amount = 0.5
    var stages: [FilmRecipe] = []
    for (name, disable) in [
        ("all but tone", { (r: inout FilmRecipe) in r.tone.isEnabled = false }),
        ("all but spotlight", { (r: inout FilmRecipe) in r.lightShaping.isEnabled = false }),
        ("all but lens blur", { (r: inout FilmRecipe) in r.lensBlur.isEnabled = false }),
        ("all but diffusion", { (r: inout FilmRecipe) in r.diffusion.isEnabled = false }),
        ("all but halation", { (r: inout FilmRecipe) in r.halation.isEnabled = false }),
        ("all but glow", { (r: inout FilmRecipe) in r.landscapeGlow.isEnabled = false }),
        ("all but grain", { (r: inout FilmRecipe) in r.grain.isEnabled = false })
    ] as [(String, (inout FilmRecipe) -> Void)] {
        var recipe = everything
        recipe.name = name
        disable(&recipe)
        stages.append(recipe)
    }
    var recipes = FilmRecipe.builtIns.filter { $0.id != "raw" } + [everything] + stages
    if let only = ProcessInfo.processInfo.environment["GRANULAR_RENDER_BUDGET_ONLY"] {
        recipes = recipes.filter { $0.name == only }
    }

    for (width, height) in [(3840, 2160)] {
        let source = CIImage(color: CIColor(red: 0.4, green: 0.5, blue: 0.6))
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            .applyingFilter("CIRandomGenerator").cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var buffers: [CVPixelBuffer] = []
        for _ in 0 ..< 3 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_64RGBAHalf, attributes as CFDictionary, &buffer)
            buffers.append(try #require(buffer))
        }
        for recipe in recipes {
            let frames = 60
            var tasks: [CIRenderTask] = []
            // Warm up kernels and caches.
            _ = try context.startTask(toRender: try renderer.render(source, recipe: recipe),
                                      to: CIRenderDestination(pixelBuffer: buffers[0])).waitUntilCompleted()
            let started = Date()
            for frame in 0 ..< frames {
                // Each frame's pixels differ, as in real footage, so nothing
                // upstream can be reused from the last frame.
                let moving = source.clampedToExtent()
                    .transformed(by: CGAffineTransform(translationX: CGFloat(frame % 7), y: CGFloat(frame % 5)))
                    .cropped(to: source.extent)
                let image = try renderer.render(moving, recipe: recipe, grainFrame: UInt64(frame), realTime: ProcessInfo.processInfo.environment["GRANULAR_RENDER_BUDGET_FULL_SIZE"] == nil)
                tasks.append(try context.startTask(
                    toRender: image, to: CIRenderDestination(pixelBuffer: buffers[frame % buffers.count])
                ))
                if tasks.count > 2 { _ = try tasks.removeFirst().waitUntilCompleted() }
            }
            for task in tasks { _ = try task.waitUntilCompleted() }
            let perFrame = Date().timeIntervalSince(started) / Double(frames) * 1000
            print(String(format: "BUDGET %dx%d %@: %.1f ms/frame (%.0f fps)",
                         width, height, recipe.name, perFrame, 1000 / perFrame))
        }
    }
}
