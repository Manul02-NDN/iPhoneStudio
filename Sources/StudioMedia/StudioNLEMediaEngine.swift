import Foundation
@preconcurrency import AVFoundation
import AudioToolbox
import CoreMedia
import CoreVideo
import StudioCore
#if os(macOS)
import StudioVST3Host
#endif

// MARK: - Installed System Audio Units (`AUv2` / `AUv3`) & VST3 Discovery + Instantiation (`AudioUnitCatalog`)

public struct InstalledVST3PluginInfo: Identifiable, Equatable, Sendable {
    public var id: String { "\(bundlePath)|\(classIDHex)" }
    public var name: String
    public var vendor: String
    public var bundlePath: String
    public var classIDHex: String

    public init(name: String, vendor: String, bundlePath: String, classIDHex: String) {
        self.name = name
        self.vendor = vendor
        self.bundlePath = bundlePath
        self.classIDHex = classIDHex
    }

    public func makeEffectInstanceDescriptor() -> AudioUnitEffectInstanceDescriptor {
        AudioUnitEffectInstanceDescriptor(
            pluginFormat: .vst3,
            vst3BundlePath: bundlePath,
            vst3ClassIDHex: classIDHex,
            name: "\(vendor): \(name) (VST3)"
        )
    }
}

#if os(macOS)
public final class VST3WrappingAUAudioUnit: AUAudioUnit {
    public static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: 0x76737433, // 'vst3'
        componentManufacturer: 0x50685374, // 'PhSt'
        componentFlags: 0,
        componentFlagsMask: 0
    )

    private static let registrationOnce: Void = {
        AUAudioUnit.registerSubclass(
            VST3WrappingAUAudioUnit.self,
            as: componentDescription,
            name: "iPhone Studio VST3 Wrapper",
            version: 1
        )
    }()

    public static func ensureRegistered() {
        _ = registrationOnce
    }

    public var vst3Instance: StudioVST3PluginInstance?
    private var inputBus: AUAudioUnitBus!
    private var outputBus: AUAudioUnitBus!
    private var _inputBusses: AUAudioUnitBusArray!
    private var _outputBusses: AUAudioUnitBusArray!
    private var renderPCMBuffer: AVAudioPCMBuffer?

    public override var shouldBypassEffect: Bool {
        didSet { vst3Instance?.bypassed = shouldBypassEffect }
    }

    public override init(
        componentDescription: AudioComponentDescription,
        options: AudioComponentInstantiationOptions = []
    ) throws {
        try super.init(componentDescription: componentDescription, options: options)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        inputBus = try AUAudioUnitBus(format: format)
        outputBus = try AUAudioUnitBus(format: format)
        _inputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        maximumFramesToRender = 4096
    }

    public override var inputBusses: AUAudioUnitBusArray { _inputBusses }
    public override var outputBusses: AUAudioUnitBusArray { _outputBusses }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        renderPCMBuffer = AVAudioPCMBuffer(pcmFormat: inputBus.format, frameCapacity: maximumFramesToRender)
    }

    public override func deallocateRenderResources() {
        renderPCMBuffer = nil
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        return { [weak self] actionFlags, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let self, let pull = pullInputBlock else { return kAudioUnitErr_NoConnection }
            var pullFlags = AudioUnitRenderActionFlags()
            guard let scratch = self.renderPCMBuffer, frameCount <= scratch.frameCapacity else {
                return pull(&pullFlags, timestamp, frameCount, 0, outputData)
            }
            scratch.frameLength = frameCount
            let status = pull(&pullFlags, timestamp, frameCount, 0, scratch.mutableAudioBufferList)
            guard status == noErr else { return status }

            let abl = UnsafeMutableAudioBufferListPointer(scratch.mutableAudioBufferList)
            if abl.count >= 2,
               let ptrL = abl[0].mData?.assumingMemoryBound(to: Float.self),
               let ptrR = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                if !self.shouldBypassEffect, let vst = self.vst3Instance {
                    vst.processLeft(ptrL, right: ptrR, frameCount: Int32(frameCount))
                }
                let outABL = UnsafeMutableAudioBufferListPointer(outputData)
                let bytes = Int(frameCount) * MemoryLayout<Float>.size
                if outABL.count >= 1, let dstL = outABL[0].mData {
                    memcpy(dstL, ptrL, bytes)
                    outABL[0].mDataByteSize = UInt32(bytes)
                }
                if outABL.count >= 2, let dstR = outABL[1].mData {
                    memcpy(dstR, ptrR, bytes)
                    outABL[1].mDataByteSize = UInt32(bytes)
                }
            }
            return noErr
        }
    }
}
#endif

public struct InstalledAudioUnitInfo: Identifiable, Equatable, Sendable {
    public var id: String {
        "\(componentType)_\(componentSubType)_\(componentManufacturer)"
    }
    public var name: String
    public var manufacturerName: String
    public var typeName: String
    public var componentType: UInt32
    public var componentSubType: UInt32
    public var componentManufacturer: UInt32

    public init(
        name: String,
        manufacturerName: String,
        typeName: String,
        componentType: UInt32,
        componentSubType: UInt32,
        componentManufacturer: UInt32
    ) {
        self.name = name
        self.manufacturerName = manufacturerName
        self.typeName = typeName
        self.componentType = componentType
        self.componentSubType = componentSubType
        self.componentManufacturer = componentManufacturer
    }

    public var audioComponentDescription: AudioComponentDescription {
        AudioComponentDescription(
            componentType: componentType,
            componentSubType: componentSubType,
            componentManufacturer: componentManufacturer,
            componentFlags: 0,
            componentFlagsMask: 0
        )
    }

    public func makeEffectInstanceDescriptor() -> AudioUnitEffectInstanceDescriptor {
        AudioUnitEffectInstanceDescriptor(
            componentType: componentType,
            componentSubType: componentSubType,
            componentManufacturer: componentManufacturer,
            name: "\(manufacturerName): \(name)"
        )
    }
}

public struct DiscoveredAUParameter: Identifiable, Equatable, Sendable {
    public var id: UInt64 { address }
    public var address: UInt64
    public var displayName: String
    public var unitName: String?
    public var minValue: Float
    public var maxValue: Float
    public var currentValue: Float

    public init(
        address: UInt64,
        displayName: String,
        unitName: String?,
        minValue: Float,
        maxValue: Float,
        currentValue: Float
    ) {
        self.address = address
        self.displayName = displayName
        self.unitName = unitName
        self.minValue = minValue
        self.maxValue = maxValue
        self.currentValue = currentValue
    }
}

public enum AudioUnitCatalog {
    /// Discovers all system-installed `kAudioUnitType_Effect` and `kAudioUnitType_MusicEffect` Audio Units.
    public static func discoverInstalledEffectUnits() -> [InstalledAudioUnitInfo] {
        let manager = AVAudioUnitComponentManager.shared()
        let effectDesc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: 0,
            componentManufacturer: 0,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let musicEffectDesc = AudioComponentDescription(
            componentType: kAudioUnitType_MusicEffect,
            componentSubType: 0,
            componentManufacturer: 0,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        let components = manager.components(matching: effectDesc) + manager.components(matching: musicEffectDesc)
        var seen = Set<String>()
        var results: [InstalledAudioUnitInfo] = []

        for comp in components {
            let acd = comp.audioComponentDescription
            let info = InstalledAudioUnitInfo(
                name: comp.name,
                manufacturerName: comp.manufacturerName,
                typeName: comp.typeName,
                componentType: acd.componentType,
                componentSubType: acd.componentSubType,
                componentManufacturer: acd.componentManufacturer
            )
            if seen.insert(info.id).inserted {
                results.append(info)
            }
        }

        return results.sorted {
            if $0.manufacturerName != $1.manufacturerName {
                return $0.manufacturerName.localizedCaseInsensitiveCompare($1.manufacturerName) == .orderedAscending
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public static func discoverInstalledVST3Plugins() -> [InstalledVST3PluginInfo] {
        #if os(macOS)
        return StudioVST3Host.discoverInstalledVST3Plugins().map {
            InstalledVST3PluginInfo(
                name: $0.name,
                vendor: $0.vendor,
                bundlePath: $0.bundlePath,
                classIDHex: $0.classIDHex
            )
        }
        #else
        return []
        #endif
    }

    /// Instantiates a live `AVAudioUnit` (AudioUnit or wrapped VST3) from `AudioUnitEffectInstanceDescriptor`, restoring preset & parameter values.
    public static func instantiateAudioUnit(
        from descriptor: AudioUnitEffectInstanceDescriptor
    ) async throws -> AVAudioUnit {
        #if os(macOS)
        if descriptor.pluginFormat == .vst3 {
            guard let bundlePath = descriptor.vst3BundlePath,
                  let classIDHex = descriptor.vst3ClassIDHex else {
                throw StudioMediaError.audioUnitInstantiationFailed("\(descriptor.name): missing VST3 path/classID")
            }
            VST3WrappingAUAudioUnit.ensureRegistered()
            let avUnit: AVAudioUnit
            do {
                avUnit = try await AVAudioUnit.instantiate(with: VST3WrappingAUAudioUnit.componentDescription, options: [])
            } catch {
                throw StudioMediaError.audioUnitInstantiationFailed("\(descriptor.name): \(error.localizedDescription)")
            }
            guard let wrapper = avUnit.auAudioUnit as? VST3WrappingAUAudioUnit else {
                throw StudioMediaError.audioUnitInstantiationFailed("\(descriptor.name): invalid VST3 wrapper unit")
            }
            let instance = try StudioVST3PluginInstance(
                bundlePath: bundlePath,
                classIDHex: classIDHex,
                sampleRate: 48_000,
                maxBlockSize: 4096
            )
            wrapper.vst3Instance = instance
            applyDescriptorState(descriptor, to: avUnit)
            return avUnit
        }
        #endif

        let acd = AudioComponentDescription(
            componentType: descriptor.componentType,
            componentSubType: descriptor.componentSubType,
            componentManufacturer: descriptor.componentManufacturer,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        let avUnit: AVAudioUnit
        do {
            avUnit = try await AVAudioUnit.instantiate(with: acd, options: [])
        } catch {
            throw StudioMediaError.audioUnitInstantiationFailed("\(descriptor.name): \(error.localizedDescription)")
        }

        applyDescriptorState(descriptor, to: avUnit)
        return avUnit
    }

    public static func applyDescriptorState(_ descriptor: AudioUnitEffectInstanceDescriptor, to avUnit: AVAudioUnit) {
        let au = avUnit.auAudioUnit
        au.shouldBypassEffect = descriptor.isBypassed

        #if os(macOS)
        if let wrapper = au as? VST3WrappingAUAudioUnit, let vst = wrapper.vst3Instance {
            vst.bypassed = descriptor.isBypassed
            if let presetBytes = descriptor.presetData {
                _ = vst.restoreStateData(presetBytes)
            }
            return
        }
        #endif

        if let presetBytes = descriptor.presetData,
           let plist = try? PropertyListSerialization.propertyList(from: presetBytes, options: [], format: nil) as? [String: Any] {
            au.fullState = plist
        }

        if let tree = au.parameterTree {
            for (address, val) in descriptor.parameterValues {
                if let param = tree.parameter(withAddress: address) {
                    let clamped = min(max(val, param.minValue), param.maxValue)
                    param.value = clamped
                }
            }
        }
    }

    public static func inspectParameters(of avUnit: AVAudioUnit) -> [DiscoveredAUParameter] {
        guard let tree = avUnit.auAudioUnit.parameterTree else { return [] }
        return tree.allParameters.map { param in
            DiscoveredAUParameter(
                address: param.address,
                displayName: param.displayName,
                unitName: param.unitName,
                minValue: param.minValue,
                maxValue: param.maxValue,
                currentValue: param.value
            )
        }
    }

    public static func serializePresetStateData(from avUnit: AVAudioUnit) -> Data? {
        #if os(macOS)
        if let wrapper = avUnit.auAudioUnit as? VST3WrappingAUAudioUnit, let vst = wrapper.vst3Instance {
            return vst.saveStateData()
        }
        #endif
        guard let fullState = avUnit.auAudioUnit.fullState else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: fullState, format: .binary, options: 0)
    }
}

// MARK: - Ripple-Spliced Video Composition Builder (`NLECompositionBuilder`)

public enum NLECompositionBuilder {
    /// Builds a ripple-spliced `AVMutableComposition` containing only `project.keptSegments` back-to-back.
    public static func buildVideoOnlyComposition(for project: NLEProjectModel) async throws -> AVMutableComposition {
        let sourceURL = URL(fileURLWithPath: project.sourceVideoPath)
        let asset = AVURLAsset(url: sourceURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let srcVideoTrack = videoTracks.first else {
            throw StudioMediaError.noVideoTrackFound
        }
        let transform = try await srcVideoTrack.load(.preferredTransform)
        let assetDuration = try await asset.load(.duration)

        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw StudioMediaError.assetWriterInitializationFailed("Unable to create composition video track.")
        }
        compVideoTrack.preferredTransform = transform

        var insertCursor: CMTime = .zero
        for segment in project.keptSegments {
            let clampedStart = max(0.0, min(segment.startSeconds, assetDuration.seconds))
            let clampedEnd = max(clampedStart, min(segment.endSeconds, assetDuration.seconds))
            let dur = clampedEnd - clampedStart
            guard dur > 1e-4 else { continue }

            let startCM = CMTime(seconds: clampedStart, preferredTimescale: 90_000)
            let durCM = CMTime(seconds: dur, preferredTimescale: 90_000)
            let range = CMTimeRange(start: startCM, duration: durCM)
            try compVideoTrack.insertTimeRange(range, of: srcVideoTrack, at: insertCursor)
            insertCursor = CMTimeAdd(insertCursor, durCM)
        }

        return composition
    }

    @MainActor
    public static func makeVideoPreviewPlayerItem(for project: NLEProjectModel) async throws -> AVPlayerItem {
        let comp = try await buildVideoOnlyComposition(for: project)
        return AVPlayerItem(asset: comp)
    }
}

// MARK: - Multi-Track `AVAudioEngine` + AudioUnit Effect Chain Graph (`StudioNLEAudioGraph`)

public final class StudioNLEAudioGraph: @unchecked Sendable {
    public struct TrackRuntimeChain {
        public let trackID: UUID
        public let playerNode: AVAudioPlayerNode
        public let effectUnits: [AVAudioUnit]
        public let trackMixerNode: AVAudioMixerNode
        public let splicedPCMBuffer: AVAudioPCMBuffer
    }

    /// Renders the complete ripple-spliced multi-track audio mix offline through every track's
    /// instantiated `AVAudioUnit` effect chain, volume, pan, and mute settings!
    public static func renderOfflineMix(
        for project: NLEProjectModel,
        sampleRate: MasterSampleRate = .hz48000
    ) async throws -> StereoFloatAudioPayload {
        let sr = sampleRate.doubleValue
        let totalEditedSec = max(0.01, project.totalEditedDurationSeconds)
        let totalEditedFrames = max(1, Int((totalEditedSec * sr).rounded()))

        let activeTracks = project.audioTracks.filter { !$0.isMuted && $0.volume > 1e-5 }
        if activeTracks.isEmpty {
            let zeros = [Float](repeating: 0.0, count: totalEditedFrames)
            return StereoFloatAudioPayload(left: zeros, right: zeros, sampleRate: sampleRate)
        }

        guard let format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2) else {
            throw StudioMediaError.audioEngineRenderFailed("Failed to create stereo AVAudioFormat.")
        }

        let engine = AVAudioEngine()
        var chains: [TrackRuntimeChain] = []

        for trackModel in activeTracks {
            let fullDecoded = try await loadDecodedTrackStereo(trackModel: trackModel, targetSampleRate: sampleRate)
            let spliced = buildRippleSplicedStereo(
                fullLeft: fullDecoded.left,
                fullRight: fullDecoded.right,
                keptSegments: project.keptSegments,
                sampleRate: sr
            )
            guard let pcmBuf = makePCMBuffer(left: spliced.left, right: spliced.right, format: format) else {
                continue
            }

            let player = AVAudioPlayerNode()
            let trackMixer = AVAudioMixerNode()
            engine.attach(player)
            engine.attach(trackMixer)

            var instantiatedEffects: [AVAudioUnit] = []
            for fxDesc in trackModel.effectChain {
                let unit = try await AudioUnitCatalog.instantiateAudioUnit(from: fxDesc)
                engine.attach(unit)
                instantiatedEffects.append(unit)
            }

            // Connect: PlayerNode -> [AU1 -> AU2 -> ...] -> TrackMixer -> MainMixer
            var previousNode: AVAudioNode = player
            for fxUnit in instantiatedEffects {
                engine.connect(previousNode, to: fxUnit, format: format)
                previousNode = fxUnit
            }
            engine.connect(previousNode, to: trackMixer, format: format)
            engine.connect(trackMixer, to: engine.mainMixerNode, format: format)

            trackMixer.outputVolume = trackModel.isMuted ? 0.0 : trackModel.volume
            trackMixer.pan = trackModel.pan

            chains.append(
                TrackRuntimeChain(
                    trackID: trackModel.id,
                    playerNode: player,
                    effectUnits: instantiatedEffects,
                    trackMixerNode: trackMixer,
                    splicedPCMBuffer: pcmBuf
                )
            )
        }

        if chains.isEmpty {
            let zeros = [Float](repeating: 0.0, count: totalEditedFrames)
            return StereoFloatAudioPayload(left: zeros, right: zeros, sampleRate: sampleRate)
        }

        let maxRenderBlock: AVAudioFrameCount = 4096
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxRenderBlock)
            try engine.start()
        } catch {
            throw StudioMediaError.audioEngineRenderFailed(error.localizedDescription)
        }

        for chain in chains {
            chain.playerNode.scheduleBuffer(
                chain.splicedPCMBuffer,
                at: AVAudioTime(sampleTime: 0, atRate: sr),
                options: [],
                completionCallbackType: .dataPlayedBack,
                completionHandler: nil
            )
            chain.playerNode.play()
        }

        guard let scratchBuffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: maxRenderBlock) else {
            engine.stop()
            throw StudioMediaError.audioEngineRenderFailed("Unable to allocate offline render scratch buffer.")
        }

        var outLeft: [Float] = []
        var outRight: [Float] = []
        outLeft.reserveCapacity(totalEditedFrames)
        outRight.reserveCapacity(totalEditedFrames)

        while outLeft.count < totalEditedFrames {
            let remaining = totalEditedFrames - outLeft.count
            let framesToRender = AVAudioFrameCount(min(Int(maxRenderBlock), remaining))
            let status = try engine.renderOffline(framesToRender, to: scratchBuffer)

            switch status {
            case .success:
                let rendered = Int(scratchBuffer.frameLength)
                if let chData = scratchBuffer.floatChannelData, rendered > 0 {
                    let lPtr = chData[0]
                    let rPtr = scratchBuffer.format.channelCount > 1 ? chData[1] : chData[0]
                    for i in 0..<rendered {
                        outLeft.append(min(1.0, max(-1.0, lPtr[i])))
                        outRight.append(min(1.0, max(-1.0, rPtr[i])))
                    }
                } else {
                    outLeft.append(contentsOf: repeatElement(0.0, count: Int(framesToRender)))
                    outRight.append(contentsOf: repeatElement(0.0, count: Int(framesToRender)))
                }

            case .insufficientDataFromInputNode:
                outLeft.append(contentsOf: repeatElement(0.0, count: Int(framesToRender)))
                outRight.append(contentsOf: repeatElement(0.0, count: Int(framesToRender)))

            case .cannotDoInCurrentContext:
                try await Task.sleep(nanoseconds: 1_000_000)

            case .error:
                engine.stop()
                throw StudioMediaError.audioEngineRenderFailed("Offline render returned .error status.")

            @unknown default:
                engine.stop()
                throw StudioMediaError.audioEngineRenderFailed("Offline render unknown status.")
            }
        }

        engine.stop()
        return StereoFloatAudioPayload(
            left: Array(outLeft.prefix(totalEditedFrames)),
            right: Array(outRight.prefix(totalEditedFrames)),
            sampleRate: sampleRate
        )
    }

    public static func loadDecodedTrackStereo(
        trackModel: NLEAudioTrackModel,
        targetSampleRate: MasterSampleRate
    ) async throws -> StereoFloatAudioPayload {
        let url = URL(fileURLWithPath: trackModel.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StudioMediaError.audioFileReadFailed("Missing audio track file: \(url.path)")
        }

        // Fast direct WAV path when sampleRate matches
        if url.pathExtension.lowercased() == "wav",
           let (meta, chs) = try? StemFileWriter.readWAVChannels(at: url),
           !chs.isEmpty {
            var left = chs[0]
            var right = chs.count > 1 ? chs[1] : chs[0]
            if meta.sampleRate != targetSampleRate.rawValue {
                let res = AudioDriftResampler.resampleStereo(
                    left: left,
                    right: right,
                    inputSampleRate: Double(meta.sampleRate),
                    outputSampleRate: targetSampleRate.doubleValue,
                    driftPPM: 0.0
                )
                left = res.left
                right = res.right
            }
            return StereoFloatAudioPayload(left: left, right: right, sampleRate: targetSampleRate)
        }

        return try await TakeAssembler.decodeAudioFileToStereoFloat(at: url, targetSampleRate: targetSampleRate)
    }

    /// Slices and concatenates `keptSegments` from the source audio track with a `2 ms` micro-crossfade at cut boundaries.
    public static func buildRippleSplicedStereo(
        fullLeft: [Float],
        fullRight: [Float],
        keptSegments: [TimeRangeSegment],
        sampleRate: Double
    ) -> (left: [Float], right: [Float]) {
        let srcFrames = min(fullLeft.count, fullRight.count)
        guard srcFrames > 0, !keptSegments.isEmpty else { return ([], []) }

        var outL: [Float] = []
        var outR: [Float] = []
        let crossfadeSamples = max(8, Int((0.002 * sampleRate).rounded())) // 2 ms click-free splice ramp

        for (segIdx, seg) in keptSegments.enumerated() {
            let sIdx = min(srcFrames, max(0, Int((seg.startSeconds * sampleRate).rounded())))
            let eIdx = min(srcFrames, max(sIdx, Int((seg.endSeconds * sampleRate).rounded())))
            let segLen = eIdx - sIdx
            guard segLen > 0 else { continue }

            var sliceL = Array(fullLeft[sIdx..<eIdx])
            var sliceR = Array(fullRight[sIdx..<eIdx])

            if segIdx > 0 {
                let fadeInCount = min(crossfadeSamples, segLen)
                for k in 0..<fadeInCount {
                    let g = Float(Double(k) / Double(fadeInCount))
                    sliceL[k] *= g
                    sliceR[k] *= g
                }
            }
            if segIdx + 1 < keptSegments.count {
                let fadeOutCount = min(crossfadeSamples, segLen)
                for k in 0..<fadeOutCount {
                    let g = Float(Double(k) / Double(fadeOutCount))
                    let pos = segLen - 1 - k
                    sliceL[pos] *= g
                    sliceR[pos] *= g
                }
            }

            outL.append(contentsOf: sliceL)
            outR.append(contentsOf: sliceR)
        }

        return (outL, outR)
    }

    public static func makePCMBuffer(
        left: [Float],
        right: [Float],
        format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let frames = min(left.count, right.count)
        guard frames > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let chData = buf.floatChannelData else {
            return nil
        }
        buf.frameLength = AVAudioFrameCount(frames)
        left.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                chData[0].update(from: base, count: frames)
            }
        }
        if format.channelCount > 1 {
            right.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    chData[1].update(from: base, count: frames)
                }
            }
        }
        return buf
    }
}

// MARK: - Live Synchronized Video + Multi-Track AudioUnit Preview Controller (`StudioNLELivePlayer`)

public final class StudioNLELivePlayer: @unchecked Sendable {
    public let videoPlayer = AVPlayer()
    private let audioEngine = AVAudioEngine()
    private let lock = NSLock()

    private var activeChains: [StudioNLEAudioGraph.TrackRuntimeChain] = []
    private var currentProject: NLEProjectModel?
    private let sampleRate: MasterSampleRate = .hz48000
    private var playGeneration: UInt64 = 0

    public init() {}

    deinit {
        stop()
    }

    public func load(project: NLEProjectModel) async throws {
        stop()
        let item = try await NLECompositionBuilder.makeVideoPreviewPlayerItem(for: project)
        await MainActor.run {
            videoPlayer.replaceCurrentItem(with: item)
            videoPlayer.isMuted = true
        }

        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate.doubleValue, channels: 2) else {
            return
        }

        var builtChains: [StudioNLEAudioGraph.TrackRuntimeChain] = []
        for track in project.audioTracks {
            guard let full = try? await StudioNLEAudioGraph.loadDecodedTrackStereo(trackModel: track, targetSampleRate: sampleRate) else {
                continue
            }
            let spliced = StudioNLEAudioGraph.buildRippleSplicedStereo(
                fullLeft: full.left,
                fullRight: full.right,
                keptSegments: project.keptSegments,
                sampleRate: sampleRate.doubleValue
            )
            guard let pcmBuf = StudioNLEAudioGraph.makePCMBuffer(left: spliced.left, right: spliced.right, format: format) else {
                continue
            }

            let playerNode = AVAudioPlayerNode()
            let trackMixer = AVAudioMixerNode()
            audioEngine.attach(playerNode)
            audioEngine.attach(trackMixer)

            var fxUnits: [AVAudioUnit] = []
            for fxDesc in track.effectChain {
                if let unit = try? await AudioUnitCatalog.instantiateAudioUnit(from: fxDesc) {
                    audioEngine.attach(unit)
                    fxUnits.append(unit)
                }
            }

            var prev: AVAudioNode = playerNode
            for u in fxUnits {
                audioEngine.connect(prev, to: u, format: format)
                prev = u
            }
            audioEngine.connect(prev, to: trackMixer, format: format)
            audioEngine.connect(trackMixer, to: audioEngine.mainMixerNode, format: format)

            trackMixer.outputVolume = track.isMuted ? 0.0 : track.volume
            trackMixer.pan = track.pan

            builtChains.append(
                StudioNLEAudioGraph.TrackRuntimeChain(
                    trackID: track.id,
                    playerNode: playerNode,
                    effectUnits: fxUnits,
                    trackMixerNode: trackMixer,
                    splicedPCMBuffer: pcmBuf
                )
            )
        }

        lock.withLock {
            self.activeChains = builtChains
            self.currentProject = project
        }
    }

    public func play(fromEditedSeconds startSeconds: Double = 0.0) {
        let (chains, gen) = lock.withLock { () -> ([StudioNLEAudioGraph.TrackRuntimeChain], UInt64) in
            playGeneration &+= 1
            return (activeChains, playGeneration)
        }
        let clampedSec = max(0.0, startSeconds)
        let targetCM = CMTime(seconds: clampedSec, preferredTimescale: 600)
        videoPlayer.pause()
        for chain in chains {
            chain.playerNode.stop()
        }

        // Wait for exact frame seek before launching audio + video together in tight sync.
        videoPlayer.seek(to: targetCM, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            guard let self else { return }
            let stillCurrent = self.lock.withLock { self.playGeneration == gen }
            guard stillCurrent else { return }
            if !chains.isEmpty {
                if !self.audioEngine.isRunning {
                    try? self.audioEngine.start()
                }
                let sr = self.sampleRate.doubleValue
                let offsetFrame = AVAudioFramePosition((clampedSec * sr).rounded())
                for chain in chains {
                    chain.playerNode.stop()
                    let totalFrames = AVAudioFramePosition(chain.splicedPCMBuffer.frameLength)
                    if offsetFrame < totalFrames,
                       let subBuffer = Self.slicePCMBuffer(chain.splicedPCMBuffer, fromFrame: Int(offsetFrame)) {
                        chain.playerNode.scheduleBuffer(subBuffer, at: nil, options: [], completionHandler: nil)
                        chain.playerNode.play()
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lock.withLock({ self.playGeneration == gen }) else { return }
                self.videoPlayer.play()
            }
        }
    }

    public func pause() {
        lock.withLock { playGeneration &+= 1 }
        videoPlayer.pause()
        let chains = lock.withLock { activeChains }
        for chain in chains {
            chain.playerNode.pause()
        }
    }

    public func stop() {
        videoPlayer.pause()
        let chains = lock.withLock { () -> [StudioNLEAudioGraph.TrackRuntimeChain] in
            let c = activeChains
            activeChains.removeAll()
            return c
        }
        for chain in chains {
            chain.playerNode.stop()
            audioEngine.detach(chain.playerNode)
            for u in chain.effectUnits {
                audioEngine.detach(u)
            }
            audioEngine.detach(chain.trackMixerNode)
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
    }

    public func liveEffectUnits(forTrackID trackID: UUID) -> [AVAudioUnit] {
        lock.withLock {
            activeChains.first(where: { $0.trackID == trackID })?.effectUnits ?? []
        }
    }

    public func updateTrackMixParameters(trackID: UUID, volume: Float, pan: Float, isMuted: Bool) {
        lock.withLock {
            guard let chain = activeChains.first(where: { $0.trackID == trackID }) else { return }
            chain.trackMixerNode.outputVolume = isMuted ? 0.0 : volume
            chain.trackMixerNode.pan = pan
        }
    }

    private static func slicePCMBuffer(_ source: AVAudioPCMBuffer, fromFrame startFrame: Int) -> AVAudioPCMBuffer? {
        let total = Int(source.frameLength)
        guard startFrame >= 0, startFrame < total else { return nil }
        if startFrame == 0 { return source }
        let rem = total - startFrame
        guard let sub = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: AVAudioFrameCount(rem)),
              let srcCh = source.floatChannelData,
              let dstCh = sub.floatChannelData else {
            return nil
        }
        sub.frameLength = AVAudioFrameCount(rem)
        for c in 0..<Int(source.format.channelCount) {
            dstCh[c].update(from: srcCh[c].advanced(by: startFrame), count: rem)
        }
        return sub
    }
}

// MARK: - Frame-Accurate Ripple-Spliced Video + Offline AudioUnit Mix Exporter (`NLEExporter`)

public final class NLEExporter: @unchecked Sendable {
    private let scaler = PixelBufferScaler()

    public init() {}

    /// Exports the edited `NLEProjectModel` (`keptSegments` ripple splice + offline-rendered multi-track
    /// `AVAudioUnit` effect chains) into a finished SDR Rec.709 `.mov` file.
    public func exportEditedMOV(
        project: NLEProjectModel,
        destinationURL: URL,
        videoCodec: VideoCodecOption = .h264,
        targetBitrateMbps: Int = 25,
        audioFormat: MasterAudioFormat = .aac160k,
        sampleRate: MasterSampleRate = .hz48000
    ) async throws -> CompletedTakeRecord {
        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        // 1. Offline-render the multi-track AudioUnit-processed stereo mix
        let renderedAudio = try await StudioNLEAudioGraph.renderOfflineMix(
            for: project,
            sampleRate: sampleRate
        )

        // 2. Build ripple-spliced video composition for `project.keptSegments` and decode cleanly across GOPs
        let srcURL = URL(fileURLWithPath: project.sourceVideoPath)
        let srcMetrics = try await TakeAssembler.measureVideoTrackMetrics(at: srcURL)
        let videoComposition = try await NLECompositionBuilder.buildVideoOnlyComposition(for: project)
        let compTracks = try await videoComposition.loadTracks(withMediaType: .video)
        guard let compVideoTrack = compTracks.first else {
            throw StudioMediaError.noVideoTrackFound
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: videoComposition)
        } catch {
            throw StudioMediaError.assetReaderInitializationFailed(error.localizedDescription)
        }

        let decodeSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let readerOut = AVAssetReaderTrackOutput(track: compVideoTrack, outputSettings: decodeSettings)
        readerOut.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOut) else {
            throw StudioMediaError.assetReaderInitializationFailed("Unable to attach composition video reader output.")
        }
        reader.add(readerOut)

        let outW = max(2, srcMetrics.width & ~1)
        let outH = max(2, srcMetrics.height & ~1)
        let fpsInt = max(15, min(120, Int(srcMetrics.fps.rounded())))

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mov)
        } catch {
            throw StudioMediaError.assetWriterInitializationFailed(error.localizedDescription)
        }

        let vSettings = LocalTakeVideoRecorder.makeVideoOutputSettings(
            width: outW,
            height: outH,
            fps: fpsInt,
            codec: videoCodec,
            targetBitrateMbps: targetBitrateMbps
        )
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        videoInput.expectsMediaDataInRealTime = false
        let pbAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            kCVPixelBufferWidthKey as String: outW,
            kCVPixelBufferHeightKey as String: outH,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: pbAttrs
        )
        guard writer.canAdd(videoInput) else {
            throw StudioMediaError.assetWriterInitializationFailed("Unable to add NLE video writer input.")
        }
        writer.add(videoInput)

        let aSettings = TakeAssembler.makeMasterAudioOutputSettings(format: audioFormat, sampleRate: sampleRate)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
        audioInput.expectsMediaDataInRealTime = false
        var attachedAudio = false
        if renderedAudio.frameCount > 0 && writer.canAdd(audioInput) {
            writer.add(audioInput)
            attachedAudio = true
        }

        guard reader.startReading() else {
            throw StudioMediaError.assetReaderInitializationFailed(reader.error?.localizedDescription ?? "NLE reader start failed.")
        }
        guard writer.startWriting() else {
            throw StudioMediaError.assetWriterInitializationFailed(writer.error?.localizedDescription ?? "Writer start failed.")
        }
        writer.startSession(atSourceTime: .zero)

        let targetEditedDuration = max(0.01, project.totalEditedDurationSeconds)
        let frameStepSec = 1.0 / Double(fpsInt)
        final class NLEVideoPumpState: @unchecked Sendable {
            let trackReaderOut: AVAssetReaderTrackOutput
            let pbAdaptor: AVAssetWriterInputPixelBufferAdaptor
            var lastWrittenPTS: CMTime?
            var frameError: Error?

            init(
                trackReaderOut: AVAssetReaderTrackOutput,
                pbAdaptor: AVAssetWriterInputPixelBufferAdaptor
            ) {
                self.trackReaderOut = trackReaderOut
                self.pbAdaptor = pbAdaptor
            }
        }
        let pumpState = NLEVideoPumpState(trackReaderOut: readerOut, pbAdaptor: adaptor)
        let localScaler = self.scaler

        try await ConcurrentAssetWriterPump.pumpVideoAndAudioConcurrently(
            videoInput: videoInput,
            produceNextVideoFrame: {
                while let sbuf = pumpState.trackReaderOut.copyNextSampleBuffer() {
                    let rawPTS = CMSampleBufferGetPresentationTimeStamp(sbuf)
                    guard rawPTS.isNumeric, let pb = CMSampleBufferGetImageBuffer(sbuf) else { continue }
                    let ptsSec = CMTimeGetSeconds(rawPTS)
                    if ptsSec < -1e-4 || ptsSec >= targetEditedDuration - 1e-4 {
                        continue
                    }

                    var editedPTS = CMTime(seconds: max(0.0, ptsSec), preferredTimescale: 90_000)
                    if let prev = pumpState.lastWrittenPTS, CMTimeCompare(editedPTS, prev) <= 0 {
                        editedPTS = CMTimeAdd(prev, CMTime(seconds: frameStepSec * 0.5, preferredTimescale: 90_000))
                    }

                    do {
                        let formattedPB = try localScaler.renderTransformedBuffer(
                            sourceBuffer: pb,
                            outputWidth: outW,
                            outputHeight: outH,
                            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            useLanczosHighQuality: false
                        )
                        if pumpState.pbAdaptor.append(formattedPB, withPresentationTime: editedPTS) {
                            pumpState.lastWrittenPTS = editedPTS
                            return true
                        }
                        return false
                    } catch {
                        pumpState.frameError = error
                        return false
                    }
                }
                return false
            },
            audioInput: attachedAudio ? audioInput : nil,
            stereoAudio: attachedAudio ? renderedAudio : nil
        )

        if let frameError = pumpState.frameError {
            writer.cancelWriting()
            throw frameError
        }

        // Cap the exported QuickTime session at the exact ripple-spliced duration!
        writer.endSession(atSourceTime: CMTime(seconds: targetEditedDuration, preferredTimescale: 90_000))

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }

        if writer.status == .failed {
            throw StudioMediaError.assetWriterInitializationFailed(writer.error?.localizedDescription ?? "NLE MOV export failed.")
        }

        let exportedMetrics = try await TakeAssembler.measureVideoTrackMetrics(at: destinationURL)
        return CompletedTakeRecord(
            displayName: destinationURL.lastPathComponent,
            outputFileURLPath: destinationURL.path,
            fullFrameFileURLPath: nil,
            stemFilePaths: [],
            resolutionWidth: exportedMetrics.width,
            resolutionHeight: exportedMetrics.height,
            fps: exportedMetrics.fps,
            videoCodec: videoCodec,
            audioFormat: audioFormat,
            sampleRate: sampleRate,
            durationSeconds: exportedMetrics.durationSeconds,
            measuredVideoAverageBitrateMbps: exportedMetrics.averageBitrateMbps,
            savedToIPhonePhotosAssetID: nil
        )
    }
}
