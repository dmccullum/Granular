import AVFoundation
import Foundation
import Testing
@testable import GranularCore

@Test func videoFramesGetTheirOwnGrain() {
    #expect(FilmRenderer.mappedGrainSeed(42) == FilmRenderer.mappedGrainSeed(42, frame: 0))
    let seeds = (0 ..< 240).map { FilmRenderer.mappedGrainSeed(42, frame: UInt64($0)) }
    #expect(Set(seeds).count == seeds.count)
}

@Test func sidewaysPhoneClipsAreTurnedUpright() {
    #expect(VideoProcessor.orientation(for: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)) == .right)
    #expect(VideoProcessor.orientation(for: .identity) == .up)
    #expect(VideoProcessor.evenSize(CGSize(width: 1081, height: 607)) == CGSize(width: 1080, height: 606))
}

/// Set GRANULAR_TEST_VIDEO to a movie to develop it end to end.
@Test(.enabled(if: ProcessInfo.processInfo.environment["GRANULAR_TEST_VIDEO"] != nil))
func developsAMovie() async throws {
    let source = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GRANULAR_TEST_VIDEO"]!)
    let recipe = try #require(FilmRecipe.builtIns.first { $0.id != "raw" })
    let processor = VideoProcessor(renderer: try FilmRenderer())
    let started = Date()
    let output = try await processor.process(
        sourceURL: source,
        destinationFolder: source.deletingLastPathComponent(),
        recipe: recipe,
        options: OutputOptions()
    )
    print("Developed \(output.lastPathComponent) in \(Date().timeIntervalSince(started)) s")

    let input = AVURLAsset(url: source)
    let result = AVURLAsset(url: output)
    let inputDuration = try await input.load(.duration).seconds
    let outputDuration = try await result.load(.duration).seconds
    #expect(abs(inputDuration - outputDuration) < 0.1)
    #expect(try await result.loadTracks(withMediaType: .audio).count
        == input.loadTracks(withMediaType: .audio).count)
    let track = try #require(try await result.loadTracks(withMediaType: .video).first)
    let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
    #expect(transform == .identity)
    print("Output size \(size)")
}
