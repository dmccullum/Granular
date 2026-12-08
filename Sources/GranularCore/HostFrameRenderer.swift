import CoreImage
import Foundation
import Metal

/// How a host app's frame is laid out in memory.
public enum HostPixelFormat: Int32, Sendable {
    /// After Effects 8-bit ARGB.
    case argb8 = 1
    /// After Effects 32-bit float ARGB.
    case argbFloat = 2
    /// Premiere Pro 8-bit BGRA.
    case bgra8 = 3
    /// Premiere Pro 32-bit float BGRA, on the CPU or in a GPU buffer.
    case bgraFloat = 4
}

/// The look an effect instance asks for: a recipe and how strongly each of
/// its stages applies, where 1 is the recipe as saved.
public struct HostEffectSettings: Sendable {
    public var recipe: FilmRecipe
    public var grain: Double = 1
    public var halation: Double = 1
    public var diffusion: Double = 1
    public var light: Double = 1
    public var seedOffset: UInt32 = 0
    /// The frame's place in the clip, for grain that changes every frame.
    public var frame: UInt64 = 0
    /// Premiere Pro's frames carry straight alpha; After Effects' are premultiplied.
    public var straightAlpha = false

    public init(recipe: FilmRecipe) {
        self.recipe = recipe
    }

    /// The recipe with each stage's strength applied.
    public var adjustedRecipe: FilmRecipe {
        var recipe = recipe
        recipe.grain.amount *= max(0, grain)
        recipe.grain.seed &+= seedOffset
        recipe.halation.amount *= max(0, halation)
        recipe.diffusion.amount *= max(0, diffusion)
        recipe.lightShaping.amountStops *= max(0, light)
        return recipe
    }
}

public enum HostFrameError: Error {
    case unsupportedLayout
    case renderFailed
}

/// Renders frames that belong to a host app, such as Premiere Pro or After
/// Effects, in place in the host's own memory: Metal buffers on the GPU, or
/// bitmaps on the CPU. Frames are Rec. 709, as video is.
public final class HostFrameRenderer: @unchecked Sendable {
    private let renderer: FilmRenderer
    private let swapRedBlue: CIColorKernel
    private let argbToRGBA: CIColorKernel
    private let rgbaToARGB: CIColorKernel
    private let bitmapContext: CIContext
    private let lock = NSLock()
    private var queueContexts: [ObjectIdentifier: CIContext] = [:]
    private let rec709 = CGColorSpace(name: CGColorSpace.itur_709)!

    public init() throws {
        renderer = try FilmRenderer()
        let library = try FilmRenderer.kernelLibrary()
        swapRedBlue = try CIColorKernel(functionName: "hostSwapRedBlue", fromMetalLibraryData: library)
        argbToRGBA = try CIColorKernel(functionName: "hostARGBToRGBA", fromMetalLibraryData: library)
        rgbaToARGB = try CIColorKernel(functionName: "hostRGBAToARGB", fromMetalLibraryData: library)
        bitmapContext = Self.makeContext(device: MTLCreateSystemDefaultDevice())
    }

    private static func makeContext(device: MTLDevice?, queue: MTLCommandQueue? = nil) -> CIContext {
        let options: [CIContextOption: Any] = [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .name: "Granular Effect"
        ]
        if let queue { return CIContext(mtlCommandQueue: queue, options: options) }
        if let device { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }

    /// One context per host queue, so Core Image's work lands on the queue
    /// the host reads the frame from, in order with its own.
    private func context(for queue: MTLCommandQueue) -> CIContext {
        lock.lock()
        defer { lock.unlock() }
        let key = ObjectIdentifier(queue)
        if let context = queueContexts[key] { return context }
        let context = Self.makeContext(device: queue.device, queue: queue)
        queueContexts[key] = context
        return context
    }

    private func apply(_ kernel: CIColorKernel, _ image: CIImage) throws -> CIImage {
        guard let output = kernel.apply(extent: image.extent, arguments: [image]) else {
            throw HostFrameError.renderFailed
        }
        return output
    }

    /// The host's pixels as an image in Core Image's working space.
    private func incoming(_ raw: CIImage, format: HostPixelFormat, straightAlpha: Bool) throws -> CIImage {
        var image = raw
        switch format {
        case .argbFloat: image = try apply(argbToRGBA, image)
        case .bgraFloat: image = try apply(swapRedBlue, image)
        case .argb8, .bgra8: break
        }
        if straightAlpha { image = image.premultiplyingAlpha() }
        return image.matchedToWorkingSpace(from: rec709) ?? image
    }

    /// The developed image, laid out as the host's pixels.
    private func outgoing(_ developed: CIImage, format: HostPixelFormat, straightAlpha: Bool) throws -> CIImage {
        var image = developed.matchedFromWorkingSpace(to: rec709) ?? developed
        if straightAlpha { image = image.unpremultiplyingAlpha() }
        switch format {
        case .argbFloat: image = try apply(rgbaToARGB, image)
        case .bgraFloat: image = try apply(swapRedBlue, image)
        case .argb8, .bgra8: break
        }
        return image
    }

    private func develop(_ image: CIImage, settings: HostEffectSettings) throws -> CIImage {
        try renderer.render(image, recipe: settings.adjustedRecipe, grainFrame: settings.frame, realTime: true)
            .cropped(to: image.extent)
    }

    // MARK: GPU

    /// Develops a BGRA float frame from `source` into `destination`, both the
    /// host's Metal buffers, encoding the work on the host's `queue`. It
    /// returns once the work is committed; the host's own later work on the
    /// same queue sees the result.
    public func render(
        source: MTLBuffer, sourceRowBytes: Int,
        destination: MTLBuffer, destinationRowBytes: Int,
        width: Int, height: Int,
        queue: MTLCommandQueue,
        settings: HostEffectSettings
    ) throws {
        guard width > 0, height > 0, let commandBuffer = queue.makeCommandBuffer() else {
            throw HostFrameError.renderFailed
        }
        commandBuffer.label = "Granular"
        let device = queue.device
        let inputTexture = try texture(over: source, rowBytes: sourceRowBytes, width: width, height: height,
                                       device: device, usage: .shaderRead, commandBuffer: commandBuffer, copyIn: true)
        let outputTexture = try texture(over: destination, rowBytes: destinationRowBytes, width: width, height: height,
                                        device: device, usage: [.shaderWrite, .shaderRead], commandBuffer: nil, copyIn: false)

        // Metal's first row is the top of the frame; Core Image's is the bottom.
        guard let raw = CIImage(mtlTexture: inputTexture.texture, options: [.colorSpace: NSNull()]) else {
            throw HostFrameError.renderFailed
        }
        let upright = raw.oriented(.downMirrored)
        let developed = try develop(
            try incoming(upright, format: .bgraFloat, straightAlpha: settings.straightAlpha), settings: settings
        )
        let output = try outgoing(developed, format: .bgraFloat, straightAlpha: settings.straightAlpha)

        let target = CIRenderDestination(mtlTexture: outputTexture.texture, commandBuffer: commandBuffer)
        target.colorSpace = nil
        target.isFlipped = true
        target.alphaMode = .premultiplied
        _ = try context(for: queue).startTask(
            toRender: output, from: CGRect(x: 0, y: 0, width: width, height: height), to: target, at: .zero
        )

        if !outputTexture.isView, let blit = commandBuffer.makeBlitCommandEncoder() {
            // The host's rows aren't laid out as a texture can be; copy back.
            blit.copy(from: outputTexture.texture, sourceSlice: 0, sourceLevel: 0,
                      sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: width, height: height, depth: 1),
                      to: destination, destinationOffset: 0,
                      destinationBytesPerRow: destinationRowBytes,
                      destinationBytesPerImage: destinationRowBytes * height)
            blit.endEncoding()
        }
        commandBuffer.commit()
    }

    /// A texture reading or writing the buffer's memory directly when its
    /// rows are aligned as Metal requires, or a copy otherwise.
    private func texture(
        over buffer: MTLBuffer, rowBytes: Int, width: Int, height: Int,
        device: MTLDevice, usage: MTLTextureUsage, commandBuffer: MTLCommandBuffer?, copyIn: Bool
    ) throws -> (texture: MTLTexture, isView: Bool) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false
        )
        descriptor.usage = usage
        let alignment = device.minimumLinearTextureAlignment(for: .rgba32Float)
        if rowBytes % alignment == 0, rowBytes >= width * 16, buffer.length >= rowBytes * height {
            descriptor.storageMode = buffer.storageMode
            descriptor.resourceOptions = buffer.resourceOptions
            if let view = buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: rowBytes) {
                return (view, true)
            }
        }
        descriptor.storageMode = .private
        guard let copy = device.makeTexture(descriptor: descriptor) else { throw HostFrameError.unsupportedLayout }
        if copyIn {
            guard let commandBuffer, let blit = commandBuffer.makeBlitCommandEncoder() else {
                throw HostFrameError.renderFailed
            }
            blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: rowBytes,
                      sourceBytesPerImage: rowBytes * height,
                      sourceSize: MTLSize(width: width, height: height, depth: 1),
                      to: copy, destinationSlice: 0, destinationLevel: 0,
                      destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            blit.endEncoding()
        }
        return (copy, false)
    }

    // MARK: CPU

    /// Develops a frame in host memory on the CPU side; the work itself
    /// still runs on the GPU. Returns once `destination` holds the result.
    public func render(
        source: UnsafeRawPointer, sourceRowBytes: Int,
        destination: UnsafeMutableRawPointer, destinationRowBytes: Int,
        width: Int, height: Int,
        format: HostPixelFormat,
        settings: HostEffectSettings
    ) throws {
        guard width > 0, height > 0 else { throw HostFrameError.renderFailed }
        let ciFormat: CIFormat = switch format {
        case .argb8: .ARGB8
        case .bgra8: .BGRA8
        case .argbFloat, .bgraFloat: .RGBAf
        }
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: source),
                        count: sourceRowBytes * height, deallocator: .none)
        let raw = CIImage(bitmapData: data, bytesPerRow: sourceRowBytes,
                          size: CGSize(width: width, height: height), format: ciFormat, colorSpace: nil)
        let developed = try develop(
            try incoming(raw, format: format, straightAlpha: settings.straightAlpha), settings: settings
        )
        let output = try outgoing(developed, format: format, straightAlpha: settings.straightAlpha)
        bitmapContext.render(output, toBitmap: destination, rowBytes: destinationRowBytes,
                             bounds: CGRect(x: 0, y: 0, width: width, height: height),
                             format: ciFormat, colorSpace: nil)
    }
}

public extension HostFrameRenderer {
    /// The recipes an effect offers: the built-in looks in their fixed order,
    /// then the recipes saved in Granular.
    static func availableRecipes() -> [FilmRecipe] {
        FilmRecipe.builtIns.filter { $0.id != "raw" } + GranularPreferences.savedRecipes().recipes
    }
}
