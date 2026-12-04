import AVFoundation
import Foundation
import SwiftUI

@MainActor
final class RemoteAudioPlayer: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var errorMessage: String?
    @Published var isMuted = false {
        didSet { playerNode?.volume = isMuted ? 0 : 1 }
    }

    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var cachedFormat: AVAudioFormat?
    private var formatKey = ""
    private var scheduledFrames = 0
    private var flushGeneration: UInt64 = 0
    private var sampleRate = 48_000.0
    private var observers: [NSObjectProtocol] = []

    func start() {
        guard !isActive else { return }
        isActive = true
        errorMessage = nil
        installObserversIfNeeded()
        configureAudioSession()
    }

    func stop() {
        guard isActive || engine != nil else { return }
        removeObservers()
        flushGeneration &+= 1
        playerNode?.stop()
        engine?.stop()
        engine = nil
        playerNode = nil
        cachedFormat = nil
        formatKey = ""
        scheduledFrames = 0
        isActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func receive(_ chunk: RemoteMacAudioChunk) {
        guard isActive, !isMuted else { return }
        guard chunk.sampleRate >= 8_000,
              chunk.sampleRate <= 192_000,
              (1...8).contains(chunk.channelCount),
              !chunk.pcmData.isEmpty else { return }

        let key = "\(chunk.sampleRate)-\(chunk.channelCount)"
        if key != formatKey || engine == nil || playerNode == nil || cachedFormat == nil {
            guard rebuild(sampleRate: chunk.sampleRate, channelCount: chunk.channelCount) else { return }
        }
        guard let engine, let playerNode, let format = cachedFormat else { return }
        // AVAudioPlayerNode.play() raises an uncaught NSException if the engine
        // was stopped by an interruption, route change, or dictation session.
        if !engine.isRunning {
            configureAudioSession()
            do {
                try engine.start()
            } catch {
                guard rebuild(sampleRate: chunk.sampleRate, channelCount: chunk.channelCount) else { return }
            }
        }
        guard let activeEngine = self.engine, activeEngine.isRunning,
              let activePlayer = self.playerNode,
              let activeFormat = self.cachedFormat,
              activePlayer.outputFormat(forBus: 0).sampleRate > 0 else { return }
        guard let buffer = makeBuffer(from: chunk.pcmData, format: activeFormat, channelCount: chunk.channelCount) else { return }

        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return }
        if scheduledFrames > Int(sampleRate * 0.12) {
            flushGeneration &+= 1
            activePlayer.stop()
            scheduledFrames = 0
            activePlayer.play()
        }
        let expectedGeneration = flushGeneration
        scheduledFrames += frameCount
        activePlayer.scheduleBuffer(buffer) { [weak self] in
            Task { @MainActor in
                guard let self, self.flushGeneration == expectedGeneration else { return }
                self.scheduledFrames = max(0, self.scheduledFrames - frameCount)
            }
        }
        if !activePlayer.isPlaying { activePlayer.play() }
    }

    private func installObserversIfNeeded() {
        #if os(iOS)
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, let typeRaw,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                if type == .began {
                    self.flushGeneration &+= 1
                    self.playerNode?.stop()
                    self.engine?.pause()
                    self.scheduledFrames = 0
                } else if type == .ended, self.isActive {
                    self.configureAudioSession()
                    try? self.engine?.start()
                }
            }
        }
        let routeChange = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.flushGeneration &+= 1
                self.scheduledFrames = 0
                if self.engine?.isRunning == false {
                    self.formatKey = ""
                }
            }
        }
        let configChange = center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.flushGeneration &+= 1
                self.scheduledFrames = 0
                self.formatKey = ""
            }
        }
        observers = [interruption, routeChange, configChange]
        #endif
    }

    private func removeObservers() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func rebuild(sampleRate: Double, channelCount: Int) -> Bool {
        flushGeneration &+= 1
        playerNode?.stop()
        engine?.stop()
        engine = nil
        playerNode = nil
        cachedFormat = nil
        scheduledFrames = 0
        self.sampleRate = sampleRate

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channelCount),
            interleaved: false
        ) else {
            errorMessage = "The Mac audio format is not supported."
            return false
        }

        configureAudioSession()
        let nextEngine = AVAudioEngine()
        let nextPlayer = AVAudioPlayerNode()
        nextEngine.attach(nextPlayer)
        nextEngine.connect(nextPlayer, to: nextEngine.mainMixerNode, format: format)
        nextEngine.mainMixerNode.outputVolume = 1
        nextPlayer.volume = isMuted ? 0 : 1
        nextEngine.prepare()

        do {
            try nextEngine.start()
        } catch {
            errorMessage = "Mac audio could not start."
            return false
        }

        engine = nextEngine
        playerNode = nextPlayer
        cachedFormat = format
        formatKey = "\(sampleRate)-\(channelCount)"
        errorMessage = nil
        return true
    }

    private func makeBuffer(
        from data: Data,
        format: AVAudioFormat,
        channelCount: Int
    ) -> AVAudioPCMBuffer? {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount >= channelCount,
              sampleCount.isMultiple(of: channelCount) else { return nil }
        let frameCount = sampleCount / channelCount
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(frameCount)
        ), let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(frameCount)

        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: Int16.self).baseAddress else { return }
            for frame in 0..<frameCount {
                for channel in 0..<channelCount {
                    let sample = base[frame * channelCount + channel]
                    channels[channel][frame] = Float(sample) / 32768
                }
            }
        }
        return buffer
    }

    private func configureAudioSession() {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            errorMessage = "Mac audio permission or output is unavailable."
        }
        #endif
    }
}
