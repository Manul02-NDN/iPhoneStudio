#if os(macOS)
import Foundation
import Observation
@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudioKit
import AppKit
import StudioCore
import StudioMedia
import StudioVST3Host

/// View-model driving the built-in multi-track macOS NLE Editor (Section 8).
/// Supports ripple-spliced `TimeRangeSegment` editing (In/Out, Trim Start, Trim End, Cut Middle, Undo Cut),
/// A/B toggling between Edited Timeline preview and Original Source preview, Revert to Original,
/// independent per-track Volume / Pan / Mute, real installed `AUv2`/`AUv3` Audio Unit effect chains
/// with live `AUParameterTree` + Cocoa `NSViewController` parameter editing, and `.mov` export.
@MainActor
@Observable
public final class StudioNLEViewModel {
    public struct ActiveEffectEditorSession: Identifiable {
        public let id = UUID()
        public let trackID: UUID
        public let effectID: UUID
        public var effectName: String
        public var isBypassed: Bool
        public var parameters: [DiscoveredAUParameter]
        public let audioUnit: AVAudioUnit
        public var customViewController: NSViewController?
        public var vst3EditorView: NSView?
        public var vst3PreferredSize: NSSize?
        public var vst3Instance: StudioVST3PluginInstance?
    }

    public private(set) var project: NLEProjectModel
    public private(set) var sourceMetrics: VideoTrackMetrics?
    public let livePlayer = StudioNLELivePlayer()
    public let originalSourcePlayer = AVPlayer()
    public let exporter = NLEExporter()

    public private(set) var installedAudioUnits: [InstalledAudioUnitInfo] = []
    public private(set) var installedVST3Plugins: [InstalledVST3PluginInfo] = []
    public private(set) var isPlaying: Bool = false
    public private(set) var playheadSeconds: Double = 0.0
    public var isPreviewingOriginalSource: Bool = false {
        didSet {
            if oldValue != isPreviewingOriginalSource {
                handlePreviewModeSwitched()
            }
        }
    }

    public var exportVideoCodec: VideoCodecOption = .h264
    public var exportBitrateMbps: Int = 25
    public var exportAudioFormat: MasterAudioFormat = .aac160k
    public var exportSampleRate: MasterSampleRate = .hz48000

    public private(set) var isExporting: Bool = false
    public private(set) var exportStatusMessage: String?
    public private(set) var errorMessage: String?
    public var activeEffectEditor: ActiveEffectEditorSession?

    public var onExportCompleted: ((CompletedTakeRecord) -> Void)?

    private var playheadTimer: Timer?
    private var standaloneInspectedUnits: [UUID: AVAudioUnit] = [:]

    public init(
        project: NLEProjectModel,
        sourceMetrics: VideoTrackMetrics? = nil,
        discoverSystemAudioUnits: Bool = true
    ) {
        self.project = project
        self.sourceMetrics = sourceMetrics
        if discoverSystemAudioUnits {
            self.installedAudioUnits = AudioUnitCatalog.discoverInstalledEffectUnits()
            self.installedVST3Plugins = AudioUnitCatalog.discoverInstalledVST3Plugins()
        }
        let origItem = AVPlayerItem(url: URL(fileURLWithPath: project.sourceVideoPath))
        self.originalSourcePlayer.replaceCurrentItem(with: origItem)
    }

    public func prepareInitialPlaybackGraph() async {
        if sourceMetrics == nil {
            sourceMetrics = try? await TakeAssembler.measureVideoTrackMetrics(
                at: URL(fileURLWithPath: project.sourceVideoPath)
            )
        }
        if installedAudioUnits.isEmpty {
            installedAudioUnits = AudioUnitCatalog.discoverInstalledEffectUnits()
        }
        if installedVST3Plugins.isEmpty {
            installedVST3Plugins = AudioUnitCatalog.discoverInstalledVST3Plugins()
        }
        await reloadEditedPlaybackGraph(preservePlayhead: false)
    }

    public func shutdown() {
        stopPlayheadTimer()
        isPlaying = false
        livePlayer.stop()
        originalSourcePlayer.pause()
        activeEffectEditor = nil
        standaloneInspectedUnits.removeAll()
    }

    // MARK: - Timeline Duration & Playhead Scrubbing

    public var activeTimelineDurationSeconds: Double {
        isPreviewingOriginalSource ? project.originalDurationSeconds : project.totalEditedDurationSeconds
    }

    public var canCutMiddle: Bool {
        guard !isPreviewingOriginalSource,
              let inp = project.inPointSeconds,
              let outp = project.outPointSeconds else {
            return false
        }
        let span = outp - inp
        return span >= NLEProjectModel.minimumCutSpanSeconds
            && (project.totalEditedDurationSeconds - span) >= NLEProjectModel.minimumRemainingDurationSeconds
    }

    public var canTrimStart: Bool {
        guard !isPreviewingOriginalSource else { return false }
        let target = project.inPointSeconds ?? playheadSeconds
        return target >= NLEProjectModel.minimumCutSpanSeconds
            && (project.totalEditedDurationSeconds - target) >= NLEProjectModel.minimumRemainingDurationSeconds
    }

    public var canTrimEnd: Bool {
        guard !isPreviewingOriginalSource else { return false }
        let target = project.outPointSeconds ?? playheadSeconds
        let removed = project.totalEditedDurationSeconds - target
        return removed >= NLEProjectModel.minimumCutSpanSeconds
            && target >= NLEProjectModel.minimumRemainingDurationSeconds
    }

    public var hasEditsFromOriginal: Bool {
        if project.keptSegments.count != 1 { return true }
        guard let first = project.keptSegments.first else { return false }
        return abs(first.startSeconds) > 1e-4 || abs(first.endSeconds - project.originalDurationSeconds) > 1e-3
    }

    public func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    public func play() {
        let maxDur = max(0.01, activeTimelineDurationSeconds)
        if playheadSeconds >= maxDur - 0.05 {
            playheadSeconds = 0.0
        }
        isPlaying = true
        if isPreviewingOriginalSource {
            livePlayer.pause()
            let cm = CMTime(seconds: playheadSeconds, preferredTimescale: 600)
            originalSourcePlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            originalSourcePlayer.isMuted = false
            originalSourcePlayer.play()
        } else {
            originalSourcePlayer.pause()
            livePlayer.play(fromEditedSeconds: playheadSeconds)
        }
        startPlayheadTimer()
    }

    public func pause() {
        isPlaying = false
        stopPlayheadTimer()
        livePlayer.pause()
        originalSourcePlayer.pause()
    }

    public func seek(toSeconds targetSeconds: Double) {
        let clamped = min(max(0.0, targetSeconds), max(0.0, activeTimelineDurationSeconds))
        playheadSeconds = clamped
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        if isPreviewingOriginalSource {
            originalSourcePlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            if isPlaying {
                originalSourcePlayer.play()
            }
        } else {
            if isPlaying {
                livePlayer.play(fromEditedSeconds: clamped)
            } else {
                livePlayer.videoPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    // MARK: - In/Out Markers, Trim Start, Trim End, Cut Middle (Ripple Splice) & Undo Cut

    public func setInPointAtPlayhead() {
        setInPoint(playheadSeconds)
    }

    public func setOutPointAtPlayhead() {
        setOutPoint(playheadSeconds)
    }

    public func setInPoint(_ seconds: Double?) {
        project.setInPoint(seconds)
    }

    public func setOutPoint(_ seconds: Double?) {
        project.setOutPoint(seconds)
    }

    @discardableResult
    public func trimStart(at explicitSeconds: Double? = nil) async -> Bool {
        pause()
        isPreviewingOriginalSource = false
        let target = explicitSeconds ?? project.inPointSeconds ?? playheadSeconds
        guard project.trimStart(at: target) else { return false }
        playheadSeconds = 0.0
        await reloadEditedPlaybackGraph(preservePlayhead: true)
        return true
    }

    @discardableResult
    public func trimEnd(at explicitSeconds: Double? = nil) async -> Bool {
        pause()
        isPreviewingOriginalSource = false
        let target = explicitSeconds ?? project.outPointSeconds ?? playheadSeconds
        guard project.trimEnd(at: target) else { return false }
        playheadSeconds = min(playheadSeconds, project.totalEditedDurationSeconds)
        await reloadEditedPlaybackGraph(preservePlayhead: true)
        return true
    }

    @discardableResult
    public func cutMiddle(from explicitStart: Double? = nil, to explicitEnd: Double? = nil) async -> Bool {
        pause()
        isPreviewingOriginalSource = false
        let splicePoint = explicitStart ?? project.inPointSeconds ?? playheadSeconds
        guard project.cutMiddle(from: explicitStart, to: explicitEnd) else { return false }
        playheadSeconds = min(max(0.0, splicePoint), project.totalEditedDurationSeconds)
        await reloadEditedPlaybackGraph(preservePlayhead: true)
        return true
    }

    @discardableResult
    public func undoCut() async -> Bool {
        pause()
        isPreviewingOriginalSource = false
        guard project.undoCut() else { return false }
        playheadSeconds = min(playheadSeconds, project.totalEditedDurationSeconds)
        await reloadEditedPlaybackGraph(preservePlayhead: true)
        return true
    }

    public func revertToOriginal() async {
        pause()
        isPreviewingOriginalSource = false
        project.revertToOriginal()
        playheadSeconds = 0.0
        await reloadEditedPlaybackGraph(preservePlayhead: true)
    }

    // MARK: - Per-Audio-Track Volume, Pan, Mute & Installed AudioUnit Effect Chain

    public func setTrackVolume(trackID: UUID, volume: Float) {
        guard let idx = project.audioTracks.firstIndex(where: { $0.id == trackID }) else { return }
        let clamped = min(max(volume, 0.0), 1.5)
        project.audioTracks[idx].volume = clamped
        let track = project.audioTracks[idx]
        livePlayer.updateTrackMixParameters(trackID: trackID, volume: track.volume, pan: track.pan, isMuted: track.isMuted)
    }

    public func setTrackPan(trackID: UUID, pan: Float) {
        guard let idx = project.audioTracks.firstIndex(where: { $0.id == trackID }) else { return }
        let clamped = min(max(pan, -1.0), 1.0)
        project.audioTracks[idx].pan = clamped
        let track = project.audioTracks[idx]
        livePlayer.updateTrackMixParameters(trackID: trackID, volume: track.volume, pan: track.pan, isMuted: track.isMuted)
    }

    public func resetTrackPanToCenter(trackID: UUID) {
        setTrackPan(trackID: trackID, pan: 0.0)
    }

    public func toggleTrackMute(trackID: UUID) {
        guard let idx = project.audioTracks.firstIndex(where: { $0.id == trackID }) else { return }
        project.audioTracks[idx].isMuted.toggle()
        let track = project.audioTracks[idx]
        livePlayer.updateTrackMixParameters(trackID: trackID, volume: track.volume, pan: track.pan, isMuted: track.isMuted)
    }

    @discardableResult
    public func addAudioUnitEffect(
        toTrackID trackID: UUID,
        unitInfo: InstalledAudioUnitInfo,
        reloadLiveGraph: Bool = true
    ) async -> UUID? {
        guard let idx = project.audioTracks.firstIndex(where: { $0.id == trackID }) else { return nil }
        let wasPlaying = isPlaying
        if wasPlaying { pause() }
        let descriptor = unitInfo.makeEffectInstanceDescriptor()
        project.audioTracks[idx].addEffect(descriptor)
        if reloadLiveGraph {
            await reloadEditedPlaybackGraph(preservePlayhead: true)
        }
        if wasPlaying { play() }
        return descriptor.id
    }

    @discardableResult
    public func addVST3Effect(
        toTrackID trackID: UUID,
        pluginInfo: InstalledVST3PluginInfo,
        reloadLiveGraph: Bool = true
    ) async -> UUID? {
        guard let idx = project.audioTracks.firstIndex(where: { $0.id == trackID }) else { return nil }
        let wasPlaying = isPlaying
        if wasPlaying { pause() }
        let descriptor = pluginInfo.makeEffectInstanceDescriptor()
        project.audioTracks[idx].addEffect(descriptor)
        if reloadLiveGraph {
            await reloadEditedPlaybackGraph(preservePlayhead: true)
        }
        if wasPlaying { play() }
        return descriptor.id
    }

    public func removeAudioUnitEffect(
        fromTrackID trackID: UUID,
        effectID: UUID,
        reloadLiveGraph: Bool = true
    ) async {
        guard let idx = project.audioTracks.firstIndex(where: { $0.id == trackID }) else { return }
        let wasPlaying = isPlaying
        if wasPlaying { pause() }
        if activeEffectEditor?.effectID == effectID {
            activeEffectEditor = nil
        }
        standaloneInspectedUnits.removeValue(forKey: effectID)
        project.audioTracks[idx].removeEffect(id: effectID)
        if reloadLiveGraph {
            await reloadEditedPlaybackGraph(preservePlayhead: true)
        }
        if wasPlaying { play() }
    }

    public func toggleEffectBypass(trackID: UUID, effectID: UUID) {
        guard let tIdx = project.audioTracks.firstIndex(where: { $0.id == trackID }),
              let eIdx = project.audioTracks[tIdx].effectChain.firstIndex(where: { $0.id == effectID }) else {
            return
        }
        project.audioTracks[tIdx].effectChain[eIdx].isBypassed.toggle()
        let newBypass = project.audioTracks[tIdx].effectChain[eIdx].isBypassed

        let liveUnits = livePlayer.liveEffectUnits(forTrackID: trackID)
        if eIdx < liveUnits.count {
            liveUnits[eIdx].auAudioUnit.shouldBypassEffect = newBypass
        }
        if let standalone = standaloneInspectedUnits[effectID] {
            standalone.auAudioUnit.shouldBypassEffect = newBypass
        }
        if activeEffectEditor?.effectID == effectID {
            activeEffectEditor?.isBypassed = newBypass
        }
    }

    public func openEffectParametersEditor(trackID: UUID, effectID: UUID) async {
        guard let tIdx = project.audioTracks.firstIndex(where: { $0.id == trackID }),
              let eIdx = project.audioTracks[tIdx].effectChain.firstIndex(where: { $0.id == effectID }) else {
            return
        }
        let descriptor = project.audioTracks[tIdx].effectChain[eIdx]

        let targetUnit: AVAudioUnit
        let liveUnits = livePlayer.liveEffectUnits(forTrackID: trackID)
        if eIdx < liveUnits.count {
            targetUnit = liveUnits[eIdx]
        } else if let cached = standaloneInspectedUnits[effectID] {
            targetUnit = cached
        } else {
            do {
                let instantiated = try await AudioUnitCatalog.instantiateAudioUnit(from: descriptor)
                standaloneInspectedUnits[effectID] = instantiated
                targetUnit = instantiated
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }

        AudioUnitCatalog.applyDescriptorState(descriptor, to: targetUnit)
        let params = AudioUnitCatalog.inspectParameters(of: targetUnit)

        var vst3Instance: StudioVST3PluginInstance?
        var vst3View: NSView?
        var vst3Size: NSSize?
        var cocoaVC: NSViewController?

        if descriptor.pluginFormat == .vst3,
           let wrapper = targetUnit.auAudioUnit as? VST3WrappingAUAudioUnit,
           let vst = wrapper.vst3Instance {
            vst3Instance = vst
            var preferred = NSSize(width: 720, height: 480)
            vst3View = vst.createEditorView(withPreferredSize: &preferred)
            vst3Size = preferred
        } else {
            cocoaVC = await withCheckedContinuation { continuation in
                targetUnit.auAudioUnit.requestViewController { vc in
                    continuation.resume(returning: vc)
                }
            }
        }

        activeEffectEditor = ActiveEffectEditorSession(
            trackID: trackID,
            effectID: effectID,
            effectName: descriptor.name,
            isBypassed: descriptor.isBypassed,
            parameters: params,
            audioUnit: targetUnit,
            customViewController: cocoaVC,
            vst3EditorView: vst3View,
            vst3PreferredSize: vst3Size,
            vst3Instance: vst3Instance
        )
    }

    public func closeEffectParametersEditor() {
        if let session = activeEffectEditor {
            syncPresetStateFromLiveAudioUnit(trackID: session.trackID, effectID: session.effectID, audioUnit: session.audioUnit)
            session.vst3Instance?.detachEditorView()
        }
        activeEffectEditor = nil
    }

    public func updateEffectParameter(
        trackID: UUID,
        effectID: UUID,
        address: UInt64,
        value: Float
    ) {
        guard let tIdx = project.audioTracks.firstIndex(where: { $0.id == trackID }),
              let eIdx = project.audioTracks[tIdx].effectChain.firstIndex(where: { $0.id == effectID }) else {
            return
        }

        var clampedValue = value
        let liveUnits = livePlayer.liveEffectUnits(forTrackID: trackID)
        let liveUnit: AVAudioUnit? = (eIdx < liveUnits.count) ? liveUnits[eIdx] : standaloneInspectedUnits[effectID]

        if let unit = liveUnit,
           let param = unit.auAudioUnit.parameterTree?.parameter(withAddress: address) {
            clampedValue = min(max(value, param.minValue), param.maxValue)
            param.value = clampedValue
            project.audioTracks[tIdx].effectChain[eIdx].presetData = AudioUnitCatalog.serializePresetStateData(from: unit)
        }

        project.audioTracks[tIdx].setEffectParameter(effectID: effectID, address: address, value: clampedValue)

        if activeEffectEditor?.effectID == effectID,
           let pIdx = activeEffectEditor?.parameters.firstIndex(where: { $0.address == address }) {
            activeEffectEditor?.parameters[pIdx].currentValue = clampedValue
        }
    }

    private func syncPresetStateFromLiveAudioUnit(trackID: UUID, effectID: UUID, audioUnit: AVAudioUnit) {
        guard let tIdx = project.audioTracks.firstIndex(where: { $0.id == trackID }),
              let eIdx = project.audioTracks[tIdx].effectChain.firstIndex(where: { $0.id == effectID }) else {
            return
        }
        if let tree = audioUnit.auAudioUnit.parameterTree {
            for param in tree.allParameters {
                project.audioTracks[tIdx].effectChain[eIdx].parameterValues[param.address] = param.value
            }
        }
        project.audioTracks[tIdx].effectChain[eIdx].presetData = AudioUnitCatalog.serializePresetStateData(from: audioUnit)
    }

    // MARK: - MOV Export

    @discardableResult
    public func exportEditedMOV(to destinationURL: URL) async throws -> CompletedTakeRecord {
        pause()
        if let session = activeEffectEditor {
            syncPresetStateFromLiveAudioUnit(trackID: session.trackID, effectID: session.effectID, audioUnit: session.audioUnit)
        }

        isExporting = true
        errorMessage = nil
        exportStatusMessage = destinationURL.lastPathComponent
        defer {
            isExporting = false
        }

        do {
            let record = try await exporter.exportEditedMOV(
                project: project,
                destinationURL: destinationURL,
                videoCodec: exportVideoCodec,
                targetBitrateMbps: exportBitrateMbps,
                audioFormat: exportAudioFormat,
                sampleRate: exportSampleRate
            )
            exportStatusMessage = record.displayName
            onExportCompleted?(record)
            return record
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Internal Helpers

    private func reloadEditedPlaybackGraph(preservePlayhead: Bool) async {
        do {
            try await livePlayer.load(project: project)
            if preservePlayhead {
                let cm = CMTime(seconds: min(playheadSeconds, project.totalEditedDurationSeconds), preferredTimescale: 600)
                livePlayer.videoPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
            } else {
                playheadSeconds = 0.0
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handlePreviewModeSwitched() {
        let wasPlaying = isPlaying
        pause()
        playheadSeconds = min(playheadSeconds, activeTimelineDurationSeconds)
        seek(toSeconds: playheadSeconds)
        if wasPlaying {
            play()
        }
    }

    private func startPlayheadTimer() {
        stopPlayheadTimer()
        playheadTimer = Timer.scheduledTimer(withTimeInterval: 0.033, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                let activePlayer = self.isPreviewingOriginalSource ? self.originalSourcePlayer : self.livePlayer.videoPlayer
                let sec = CMTimeGetSeconds(activePlayer.currentTime())
                let dur = max(0.01, self.activeTimelineDurationSeconds)
                if sec.isFinite && sec >= 0 {
                    self.playheadSeconds = min(sec, dur)
                    if sec >= dur - 0.015 && activePlayer.rate == 0 {
                        self.pause()
                        self.playheadSeconds = dur
                    }
                }
            }
        }
    }

    private func stopPlayheadTimer() {
        playheadTimer?.invalidate()
        playheadTimer = nil
    }

    public static func formatTimecode(_ seconds: Double) -> String {
        let safe = max(0.0, seconds)
        let totalTenths = Int((safe * 10.0).rounded(.down))
        let tenths = totalTenths % 10
        let totalSecs = totalTenths / 10
        let secs = totalSecs % 60
        let mins = (totalSecs / 60) % 60
        let hours = totalSecs / 3600
        if hours > 0 {
            return String(format: "%02d:%02d:%02d.%d", hours, mins, secs, tenths)
        }
        return String(format: "%02d:%02d.%d", mins, secs, tenths)
    }
}
#endif
