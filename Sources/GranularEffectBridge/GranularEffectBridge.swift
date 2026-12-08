import Foundation
import GranularCore
import GranularEffectAPI
import Metal

/// One renderer and one recipe list per process, so the recipe popup's
/// indices mean the same thing for the whole session.
private final class Effect {
    let renderer: HostFrameRenderer
    let recipes: [FilmRecipe]
    let defaultRecipe: Int32

    init(renderer: HostFrameRenderer) {
        self.renderer = renderer
        recipes = HostFrameRenderer.availableRecipes()
        let selected = GranularPreferences.savedRecipes().selectedID
        defaultRecipe = Int32(recipes.firstIndex { $0.id == selected } ?? 0)
    }

    func settings(_ raw: UnsafePointer<GranularEffectSettings>) -> HostEffectSettings {
        let s = raw.pointee
        let index = min(max(Int(s.recipe), 0), recipes.count - 1)
        var settings = HostEffectSettings(recipe: recipes[index])
        settings.grain = Double(s.grain)
        settings.halation = Double(s.halation)
        settings.diffusion = Double(s.diffusion)
        settings.light = Double(s.light)
        settings.seedOffset = s.seed_offset
        settings.frame = s.frame
        settings.straightAlpha = s.straight_alpha != 0
        return settings
    }
}

nonisolated(unsafe) private var shared: Effect?
private let sharedLock = NSLock()

private func effect(_ pointer: UnsafeMutableRawPointer?) -> Effect? {
    pointer.map { Unmanaged<Effect>.fromOpaque($0).takeUnretainedValue() }
}

@_cdecl("granular_effect_create")
public func granular_effect_create(_ path: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    sharedLock.lock()
    defer { sharedLock.unlock() }
    if shared == nil {
        if let path, let bundle = Bundle(path: String(cString: path)) {
            GranularResources.bundle = bundle
        }
        guard let renderer = try? HostFrameRenderer() else { return nil }
        shared = Effect(renderer: renderer)
    }
    return shared.map { Unmanaged.passUnretained($0).toOpaque() }
}

@_cdecl("granular_effect_recipe_count")
public func granular_effect_recipe_count(_ pointer: UnsafeMutableRawPointer?) -> Int32 {
    Int32(effect(pointer)?.recipes.count ?? 0)
}

@_cdecl("granular_effect_recipe_name")
public func granular_effect_recipe_name(
    _ pointer: UnsafeMutableRawPointer?, _ index: Int32, _ buffer: UnsafeMutablePointer<CChar>?, _ capacity: Int32
) {
    guard let buffer, capacity > 0 else { return }
    buffer[0] = 0
    guard let recipes = effect(pointer)?.recipes, recipes.indices.contains(Int(index)) else { return }
    // Whole characters only, so a cut never splits one.
    var name = ""
    for character in recipes[Int(index)].name {
        guard name.utf8.count + character.utf8.count < Int(capacity) else { break }
        name.append(character)
    }
    let bytes = Array(name.utf8)
    for (i, byte) in bytes.enumerated() { buffer[i] = CChar(bitPattern: byte) }
    buffer[bytes.count] = 0
}

@_cdecl("granular_effect_default_recipe")
public func granular_effect_default_recipe(_ pointer: UnsafeMutableRawPointer?) -> Int32 {
    effect(pointer)?.defaultRecipe ?? 0
}

@_cdecl("granular_effect_render_metal")
public func granular_effect_render_metal(
    _ pointer: UnsafeMutableRawPointer?, _ queue: UnsafeMutableRawPointer?,
    _ source: UnsafeMutableRawPointer?, _ sourceRowBytes: Int64,
    _ destination: UnsafeMutableRawPointer?, _ destinationRowBytes: Int64,
    _ width: Int32, _ height: Int32,
    _ settings: UnsafePointer<GranularEffectSettings>?
) -> Int32 {
    guard let effect = effect(pointer), let queue, let source, let destination, let settings,
          let commandQueue = Unmanaged<AnyObject>.fromOpaque(queue).takeUnretainedValue() as? MTLCommandQueue,
          let sourceBuffer = Unmanaged<AnyObject>.fromOpaque(source).takeUnretainedValue() as? MTLBuffer,
          let destinationBuffer = Unmanaged<AnyObject>.fromOpaque(destination).takeUnretainedValue() as? MTLBuffer
    else { return 1 }
    return autoreleasepool {
        do {
            try effect.renderer.render(
                source: sourceBuffer, sourceRowBytes: Int(sourceRowBytes),
                destination: destinationBuffer, destinationRowBytes: Int(destinationRowBytes),
                width: Int(width), height: Int(height), queue: commandQueue, settings: effect.settings(settings)
            )
            return 0
        } catch {
            return 2
        }
    }
}

@_cdecl("granular_effect_render_bitmap")
public func granular_effect_render_bitmap(
    _ pointer: UnsafeMutableRawPointer?,
    _ source: UnsafeRawPointer?, _ sourceRowBytes: Int64,
    _ destination: UnsafeMutableRawPointer?, _ destinationRowBytes: Int64,
    _ width: Int32, _ height: Int32, _ format: Int32,
    _ settings: UnsafePointer<GranularEffectSettings>?
) -> Int32 {
    guard let effect = effect(pointer), let source, let destination, let settings,
          let pixelFormat = HostPixelFormat(rawValue: format)
    else { return 1 }
    return autoreleasepool {
        do {
            try effect.renderer.render(
                source: source, sourceRowBytes: Int(sourceRowBytes),
                destination: destination, destinationRowBytes: Int(destinationRowBytes),
                width: Int(width), height: Int(height), format: pixelFormat, settings: effect.settings(settings)
            )
            return 0
        } catch {
            return 2
        }
    }
}
