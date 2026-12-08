import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import Metal
import os
import UniformTypeIdentifiers

public enum VideoProcessingError: LocalizedError {
    case noVideoTrack
    case readerFailed(String?)
    case writerFailed(String?)

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack:
            "The movie has no video to process."
        case .readerFailed(let reason):
            reason.map { "Granular could not read the movie: \($0)" } ?? "Granular could not read the movie."
        case .writerFailed(let reason):
            reason.map { "Granular could not write the movie: \($0)" } ?? "Granular could not write the movie."
        }
    }
}

/// Develops a movie frame by frame through the same pipeline as a photo.
///
/// Every frame stays on the GPU: the hardware decoder fills IOSurface-backed
/// pixel buffers, Core Image wraps them as Metal textures without a copy,
/// renders the recipe straight into buffers from the encoder's own pool, and
/// the hardware encoder reads them back from the same memory. The next frame
/// is decoded and queued on the GPU while the previous one finishes.
///
/// Output keeps the source's container (MOV or MP4), dimensions, frame
/// timing, duration and audio. H.264 sources come out as H.264; everything
/// else as HEVC. HDR footage is tone mapped to SDR Rec. 709.
public final class VideoProcessor: @unchecked Sendable {
    public static let supportedTypes: [UTType] = [
        .quickTimeMovie, .mpeg4Movie, UTType("com.apple.m4v-video")
    ].compactMap(\.self)

    public static func isSupportedVideo(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return supportedTypes.contains(type)
    }

    private let renderer: FilmRenderer
    private let context: CIContext

    public init(renderer: FilmRenderer) {
        self.renderer = renderer
        // The same working space and precision as photos, so a recipe looks
        // the same on a frame as on a still.
        let options: [CIContextOption: Any] = [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .name: "Granular Video"
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
    }

    /// Develops the movie at `sourceURL` into `destinationFolder`, named as
    /// `options` asks, and returns the new file. `progress` runs on a
    /// background queue with the fraction of the movie done.
    public func process(
        sourceURL: URL,
        destinationFolder: URL,
        recipe: FilmRecipe,
        options: OutputOptions,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let fileType = Self.fileType(for: sourceURL)
        let outputURL = OutputNaming.uniqueURL(
            template: options.filenameTemplate,
            name: sourceURL.deletingPathExtension().lastPathComponent,
            recipe: recipe.name,
            folder: destinationFolder,
            fileExtension: fileType == .mp4 ? "mp4" : "mov"
        )
        return try await process(
            sourceURL: sourceURL, destinationURL: outputURL, recipe: recipe, options: options, progress: progress
        )
    }

    public func process(
        sourceURL: URL,
        destinationURL outputURL: URL,
        recipe: FilmRecipe,
        options: OutputOptions,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoProcessingError.noVideoTrack
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let (naturalSize, transform, frameRate, dataRate, formats, timeRange) = try await videoTrack.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate, .formatDescriptions, .timeRange
        )
        let duration = try await asset.load(.duration)
        let fileType = Self.fileType(for: outputURL)

        // The picture as it's meant to be seen: a portrait phone clip is
        // stored sideways, and the recipe's center points mean the upright frame.
        let orientation = Self.orientation(for: transform)
        let uprightSize = [.left, .right].contains(orientation)
            ? CGSize(width: naturalSize.height, height: naturalSize.width)
            : naturalSize
        let sourceExtent = CGRect(origin: .zero, size: CGSize(
            width: uprightSize.width.rounded(), height: uprightSize.height.rounded()
        ))
        let outputSize = Self.evenSize(options.resizedSize(for: sourceExtent.size) ?? sourceExtent.size)

        let sourceFormat = formats.first
        let codec: AVVideoCodecType = sourceFormat.map(CMFormatDescriptionGetMediaSubType)
            == kCMVideoCodecType_H264 ? .h264 : .hevc
        let bitsPerComponent = sourceFormat.flatMap {
            CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int
        } ?? 8

        // MARK: Reading

        let reader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            // Biplanar YCbCr is what the hardware decoder makes; Core Image
            // converts it to RGB on the GPU. Ten-bit sources keep their ten bits.
            kCVPixelBufferPixelFormatTypeKey as String: bitsPerComponent > 8
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
            // HDR and wide-gamut footage is converted, and tone mapped, by
            // the decoder's pixel transfer hardware.
            AVVideoColorPropertiesKey: Self.rec709
        ])
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw VideoProcessingError.readerFailed(nil) }
        reader.add(videoOutput)

        // MARK: Writing

        let temporaryURL = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".granular-\(UUID().uuidString)")
            .appendingPathExtension(outputURL.pathExtension)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }

        let writer = try AVAssetWriter(outputURL: temporaryURL, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = true

        let fps = frameRate > 0 ? Double(frameRate) : 30
        // Grain is detail the encoder would otherwise smear away, so the
        // rate is set by the frame size rather than by the source's rate alone.
        let bitsPerPixel = codec == .h264 ? 0.25 : 0.15
        let bitRate = max(Double(dataRate) * 1.5, outputSize.width * outputSize.height * fps * bitsPerPixel)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: Int(outputSize.width),
            AVVideoHeightKey: Int(outputSize.height),
            AVVideoColorPropertiesKey: Self.rec709,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(bitRate),
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                AVVideoAllowFrameReorderingKey: true
            ]
        ])
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw VideoProcessingError.writerFailed(nil) }
        writer.add(videoInput)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(outputSize.width),
            kCVPixelBufferHeightKey as String: Int(outputSize.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])

        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in audioTracks {
            if let pair = try await Self.audioPair(for: track, reader: reader, writer: writer) {
                audioPairs.append(pair)
            }
        }

        var metadata = try await asset.load(.metadata)
        if options.stripLocationMetadata {
            metadata.removeAll { item in
                (item.identifier?.rawValue ?? "").localizedCaseInsensitiveContains("location")
            }
        }
        // MP4 can't carry QuickTime's own metadata items.
        writer.metadata = fileType == .mov ? metadata : metadata.filter { $0.keySpace == .common }

        guard reader.startReading() else { throw VideoProcessingError.readerFailed(reader.error?.localizedDescription) }
        guard writer.startWriting() else { throw VideoProcessingError.writerFailed(writer.error?.localizedDescription) }
        writer.startSession(atSourceTime: timeRange.start)

        // MARK: Frames

        let job = Job()
        let frameJob = FrameJob(
            renderer: renderer,
            context: context,
            recipe: recipe,
            orientation: orientation,
            sourceExtent: sourceExtent,
            outputSize: outputSize,
            start: timeRange.start,
            duration: duration.seconds > 0 ? duration.seconds : timeRange.duration.seconds,
            frameRate: fps,
            progress: progress
        )

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let group = DispatchGroup()
                group.enter()
                let videoQueue = DispatchQueue(label: "Granular video frames", qos: .userInitiated)
                videoInput.requestMediaDataWhenReady(on: videoQueue) {
                    frameJob.pump(output: videoOutput, input: videoInput, adaptor: adaptor, job: job, group: group)
                }
                for (index, (output, input)) in audioPairs.enumerated() {
                    group.enter()
                    let finished = OSAllocatedUnfairLock(initialState: false)
                    input.requestMediaDataWhenReady(on: DispatchQueue(label: "Granular audio \(index)")) {
                        guard !finished.withLock({ $0 }) else { return }
                        while input.isReadyForMoreMediaData {
                            guard !job.isCancelled, let sample = output.copyNextSampleBuffer() else {
                                input.markAsFinished()
                                finished.withLock { $0 = true }
                                group.leave()
                                return
                            }
                            if !input.append(sample) {
                                job.fail(VideoProcessingError.writerFailed(writer.error?.localizedDescription))
                            }
                        }
                    }
                }
                group.notify(queue: videoQueue) {
                    if let error = job.error {
                        continuation.resume(throwing: error)
                    } else if job.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume()
                    }
                }
            }
        } onCancel: {
            job.cancel()
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw VideoProcessingError.readerFailed(reader.error?.localizedDescription)
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw VideoProcessingError.writerFailed(writer.error?.localizedDescription)
        }
        progress?(1)

        if FileManager.default.fileExists(atPath: outputURL.path) {
            _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: temporaryURL)
        } else {
            try FileManager.default.moveItem(at: temporaryURL, to: outputURL)
        }
        return outputURL
    }

    // MARK: - Pieces

    nonisolated(unsafe) static let rec709: [String: Any] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
    ]

    static func fileType(for url: URL) -> AVFileType {
        ["mp4", "m4v"].contains(url.pathExtension.lowercased()) ? .mp4 : .mov
    }

    /// Encoders want whole, even dimensions for 4:2:0 chroma.
    static func evenSize(_ size: CGSize) -> CGSize {
        func even(_ value: CGFloat) -> CGFloat { max(2, (value / 2).rounded(.down) * 2) }
        return CGSize(width: even(size.width.rounded()), height: even(size.height.rounded()))
    }

    /// The rotation in a track's transform as an image orientation.
    static func orientation(for transform: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (transform.a.rounded(), transform.b.rounded(), transform.c.rounded(), transform.d.rounded()) {
        case (0, 1, -1, 0): .right
        case (-1, 0, 0, -1): .down
        case (0, -1, 1, 0): .left
        default: .up
        }
    }

    /// Passes the track's audio through untouched when the container takes
    /// it, and otherwise re-encodes it as AAC.
    private static func audioPair(
        for track: AVAssetTrack, reader: AVAssetReader, writer: AVAssetWriter
    ) async throws -> (AVAssetReaderTrackOutput, AVAssetWriterInput)? {
        let format = try await track.load(.formatDescriptions).first
        let passthroughOutput = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        let passthroughInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
        passthroughInput.expectsMediaDataInRealTime = false
        if reader.canAdd(passthroughOutput), writer.canAdd(passthroughInput) {
            reader.add(passthroughOutput)
            writer.add(passthroughInput)
            return (passthroughOutput, passthroughInput)
        }
        let basic = format.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let sampleRate = basic.map { $0.mSampleRate } ?? 48_000
        let channels = min(2, Int(basic?.mChannelsPerFrame ?? 2))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVNumberOfChannelsKey: channels,
            AVSampleRateKey: sampleRate
        ])
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: channels,
            AVSampleRateKey: sampleRate,
            AVEncoderBitRateKey: 128_000 * channels
        ])
        input.expectsMediaDataInRealTime = false
        guard reader.canAdd(output), writer.canAdd(input) else { return nil }
        reader.add(output)
        writer.add(input)
        return (output, input)
    }

    /// Cancellation and the first error, shared by the reading queues.
    private final class Job: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock<(cancelled: Bool, error: Error?)>(initialState: (false, nil))
        var isCancelled: Bool { state.withLock { $0.cancelled || $0.error != nil } }
        var error: Error? { state.withLock { $0.error } }
        func cancel() { state.withLock { $0.cancelled = true } }
        func fail(_ error: Error) {
            state.withLock { if $0.error == nil { $0.error = error } }
        }
    }

    /// Renders frames on the video queue, keeping one in flight on the GPU.
    private final class FrameJob: @unchecked Sendable {
        let renderer: FilmRenderer
        let context: CIContext
        let recipe: FilmRecipe
        let orientation: CGImagePropertyOrientation
        let sourceExtent: CGRect
        let outputSize: CGSize
        let start: CMTime
        let duration: Double
        let frameRate: Double
        let progress: (@Sendable (Double) -> Void)?
        let colorSpace = CGColorSpace(name: CGColorSpace.itur_709)!

        private var pending: (task: CIRenderTask, buffer: CVPixelBuffer, time: CMTime, sample: CMSampleBuffer)?
        private var frameCount: UInt64 = 0
        private var reportedPercent = -1
        private var isFinished = false

        init(
            renderer: FilmRenderer, context: CIContext, recipe: FilmRecipe,
            orientation: CGImagePropertyOrientation, sourceExtent: CGRect, outputSize: CGSize,
            start: CMTime, duration: Double, frameRate: Double, progress: (@Sendable (Double) -> Void)?
        ) {
            self.renderer = renderer
            self.context = context
            self.recipe = recipe
            self.orientation = orientation
            self.sourceExtent = sourceExtent
            self.outputSize = outputSize
            self.start = start
            self.duration = duration
            self.frameRate = frameRate
            self.progress = progress
        }

        func pump(
            output: AVAssetReaderTrackOutput,
            input: AVAssetWriterInput,
            adaptor: AVAssetWriterInputPixelBufferAdaptor,
            job: Job,
            group: DispatchGroup
        ) {
            guard !isFinished else { return }
            func finish() {
                if !job.isCancelled { appendPending(to: adaptor, job: job) }
                pending = nil
                input.markAsFinished()
                isFinished = true
                group.leave()
            }
            while input.isReadyForMoreMediaData {
                guard !job.isCancelled else { return finish() }
                guard let sample = output.copyNextSampleBuffer() else { return finish() }
                guard let source = CMSampleBufferGetImageBuffer(sample) else { continue }
                do {
                    let time = CMSampleBufferGetPresentationTimeStamp(sample)
                    let started = try startFrame(source, at: time, adaptor: adaptor)
                    // The new frame is queued on the GPU; the last one is
                    // almost surely done by now.
                    appendPending(to: adaptor, job: job)
                    pending = (started.task, started.buffer, time, sample)
                    report(time)
                } catch {
                    job.fail(error)
                    return finish()
                }
            }
        }

        private func startFrame(
            _ source: CVPixelBuffer, at time: CMTime, adaptor: AVAssetWriterInputPixelBufferAdaptor
        ) throws -> (task: CIRenderTask, buffer: CVPixelBuffer) {
            guard let pool = adaptor.pixelBufferPool else {
                throw VideoProcessingError.writerFailed(nil)
            }
            var created: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
            guard let buffer = created else { throw VideoProcessingError.writerFailed(nil) }
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)

            var image = CIImage(cvPixelBuffer: source).oriented(orientation)
            image = image.transformed(by: CGAffineTransform(
                translationX: -image.extent.origin.x, y: -image.extent.origin.y
            )).cropped(to: sourceExtent)
            var rendered = try renderer.render(image, recipe: recipe, grainFrame: frameIndex(at: time), realTime: true)
            if outputSize != sourceExtent.size {
                rendered = rendered.samplingLinear().transformed(by: CGAffineTransform(
                    scaleX: outputSize.width / sourceExtent.width,
                    y: outputSize.height / sourceExtent.height
                ))
            }
            let destination = CIRenderDestination(pixelBuffer: buffer)
            destination.colorSpace = colorSpace
            let task = try context.startTask(
                toRender: rendered,
                from: CGRect(origin: .zero, size: outputSize),
                to: destination,
                at: .zero
            )
            return (task, buffer)
        }

        private func appendPending(to adaptor: AVAssetWriterInputPixelBufferAdaptor, job: Job) {
            guard let pending else { return }
            self.pending = nil
            do {
                _ = try pending.task.waitUntilCompleted()
                if !adaptor.append(pending.buffer, withPresentationTime: pending.time) {
                    job.fail(VideoProcessingError.writerFailed(nil))
                }
            } catch {
                job.fail(error)
            }
        }

        /// The frame's place in the movie, from its timestamp, so the grain
        /// on a frame is the same however the movie is read.
        private func frameIndex(at time: CMTime) -> UInt64 {
            defer { frameCount += 1 }
            let seconds = (time - start).seconds
            guard seconds.isFinite, frameRate > 0 else { return frameCount }
            return UInt64(max(0, (seconds * frameRate).rounded()))
        }

        private func report(_ time: CMTime) {
            guard let progress, duration > 0 else { return }
            let fraction = min(1, max(0, (time - start).seconds / duration))
            let percent = Int(fraction * 100)
            guard percent != reportedPercent else { return }
            reportedPercent = percent
            progress(fraction)
        }
    }
}
