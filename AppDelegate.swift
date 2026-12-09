import Flutter
import UIKit
import CoreHaptics
import CoreMotion
import AVFoundation
import Darwin

// =====================================================================
// PSController native bridge (single file so it is already part of the
// Xcode target - no project.pbxproj changes needed).
//
// Channels:
//   psctl/haptics (MethodChannel): isSupported, tap, analog, setStrength,
//                                  stopAll, restart
//   psctl/audio   (MethodChannel): start, stop, setVolume, setMode, setMuted
//   psctl/motion  (EventChannel) : stream of gravity angle (radians)
//
// Audio wire format (PC -> phone, UDP):
//   u8 magic 0xA1 | u8 format 0x01 (48 kHz, stereo, s16le) | u16 seq (LE)
//   followed by interleaved s16le PCM frames (normally 240 frames = 5 ms)
// =====================================================================

// MARK: - Haptics

final class HapticsManager {
    private let queue = DispatchQueue(label: "psctl.haptics", qos: .userInteractive)
    private var engine: CHHapticEngine?
    private var analogPlayers: [Int: CHHapticAdvancedPatternPlayer] = [:]
    private(set) var supported: Bool
    var strength: Float = 1.0

    init() {
        supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        queue.async { [weak self] in self?.startEngine() }
    }

    private func startEngine() {
        guard supported else { return }
        do {
            let e = try CHHapticEngine()
            e.isAutoShutdownEnabled = false
            e.playsHapticsOnly = true
            e.stoppedHandler = { [weak self] _ in
                self?.queue.async { self?.analogPlayers.removeAll() }
            }
            e.resetHandler = { [weak self] in
                self?.queue.async {
                    self?.analogPlayers.removeAll()
                    try? self?.engine?.start()
                }
            }
            try e.start()
            engine = e
        } catch {
            engine = nil
        }
    }

    func restart() {
        queue.async {
            if self.engine == nil {
                self.startEngine()
            } else {
                try? self.engine?.start()
            }
        }
    }

    /// One-shot transient tick. intensity/sharpness are 0...1.
    func tap(intensity: Float, sharpness: Float) {
        queue.async {
            guard self.supported, let engine = self.engine else { return }
            let i = max(0, min(1, intensity * self.strength))
            let s = max(0, min(1, sharpness))
            guard i > 0.01 else { return }
            do {
                let event = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: i),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: s),
                    ],
                    relativeTime: 0
                )
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                let player = try engine.makePlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
            } catch {
                // ignore: haptics are best-effort
            }
        }
    }

    /// Continuous vibration whose intensity AND sharpness follow `magnitude` (0...1).
    func analog(id: Int, magnitude: Float) {
        queue.async {
            guard self.supported, let engine = self.engine else { return }
            let m = max(0, min(1, magnitude))
            if m < 0.04 || self.strength <= 0.01 {
                self.stopAnalogLocked(id)
                return
            }
            let intensity = max(0, min(1, (0.10 + 0.90 * m) * self.strength))
            let sharpness = max(0, min(1, 0.15 + 0.85 * m))
            do {
                var player = self.analogPlayers[id]
                if player == nil {
                    let event = CHHapticEvent(
                        eventType: .hapticContinuous,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.0),
                        ],
                        relativeTime: 0,
                        duration: 1.0
                    )
                    let pattern = try CHHapticPattern(events: [event], parameters: [])
                    let p = try engine.makeAdvancedPlayer(with: pattern)
                    p.loopEnabled = true
                    try p.start(atTime: CHHapticTimeImmediate)
                    self.analogPlayers[id] = p
                    player = p
                }
                try player?.sendParameters(
                    [
                        CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: intensity, relativeTime: 0),
                        CHHapticDynamicParameter(parameterID: .hapticSharpnessControl, value: sharpness, relativeTime: 0),
                    ],
                    atTime: CHHapticTimeImmediate
                )
            } catch {
                self.analogPlayers.removeValue(forKey: id)
            }
        }
    }

    private func stopAnalogLocked(_ id: Int) {
        if let p = analogPlayers.removeValue(forKey: id) {
            try? p.stop(atTime: CHHapticTimeImmediate)
        }
    }

    func stopAll() {
        queue.async {
            for id in Array(self.analogPlayers.keys) {
                self.stopAnalogLocked(id)
            }
        }
    }
}

// MARK: - Audio receiver (UDP -> AVAudioEngine) with audio-to-haptic option

final class AudioReceiver {
    static let hapticId = 100

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private var attached = false
    private var observer: NSObjectProtocol?

    private let lock = NSLock()
    private var running = false
    private var queued = 0
    private var primed = false
    private var prebuffer: [AVAudioPCMBuffer] = []
    private var jitterPackets = 4
    private let maxQueued = 12
    private var lastSeq: UInt16? = nil
    private var lastPacketTime: CFAbsoluteTime = 0
    private var done = DispatchSemaphore(value: 0)

    private var level: Float = 0
    private var counter = 0

    weak var haptics: HapticsManager?
    private(set) var volume: Float = 1.0
    private(set) var muted = false
    /// 0 = speaker, 1 = haptic only, 2 = both
    private(set) var mode = 0

    // MARK: control

    func setVolume(_ v: Float) {
        volume = max(0, min(1, v))
        player.volume = muted ? 0 : volume
    }

    func setMuted(_ m: Bool) {
        muted = m
        player.volume = muted ? 0 : volume
    }

    func setMode(_ m: Int) {
        mode = max(0, min(2, m))
        if mode == 0 { haptics?.analog(id: AudioReceiver.hapticId, magnitude: 0) }
    }

    func start(port: UInt16, bufferMs: Int) throws {
        stop()
        jitterPackets = max(1, min(16, bufferMs / 5))

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [])
        try session.setPreferredSampleRate(48000)
        try session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)

        if !attached {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            attached = true
            observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: nil
            ) { [weak self] _ in
                self?.restartEngine()
            }
        }
        try engine.start()
        player.volume = muted ? 0 : volume
        player.play()

        let sock = try openSocket(port: port)
        lock.lock()
        running = true
        queued = 0
        primed = false
        prebuffer.removeAll()
        lastSeq = nil
        lastPacketTime = 0
        lock.unlock()

        done = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.receiveLoop(sock)
        }
        thread.name = "psctl.audio.rx"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        lock.unlock()
        if wasRunning {
            _ = done.wait(timeout: .now() + 0.6)
        }
        player.stop()
        if engine.isRunning { engine.stop() }
        haptics?.analog(id: AudioReceiver.hapticId, magnitude: 0)
    }

    private func restartEngine() {
        lock.lock()
        queued = 0
        primed = false
        prebuffer.removeAll()
        lock.unlock()
        do {
            try engine.start()
            player.play()
        } catch {
            // will be retried on next configuration change
        }
    }

    // MARK: socket

    private func openSocket(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        if fd < 0 {
            throw NSError(domain: "psctl.audio", code: Int(errno),
                          userInfo: [NSLocalizedDescriptionKey: "socket() failed"])
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var rcvbuf: Int32 = 1 << 16
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: 0) // INADDR_ANY

        let rc = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc < 0 {
            let code = Int(errno)
            close(fd)
            throw NSError(domain: "psctl.audio", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "bind() failed on UDP port \(port)"])
        }
        return fd
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func receiveLoop(_ sock: Int32) {
        var buf = [UInt8](repeating: 0, count: 2048)
        let cap = buf.count
        while isRunning {
            let n = recv(sock, &buf, cap, 0)
            if n < 0 {
                if errno == EAGAIN || errno == EINTR { continue }
                break
            }
            if n < 8 { continue }
            handle(buf, Int(n))
        }
        close(sock)
        done.signal()
    }

    // MARK: packet handling

    private func handle(_ buf: [UInt8], _ n: Int) {
        guard buf[0] == 0xA1, buf[1] == 0x01 else { return }
        let seq = UInt16(buf[2]) | (UInt16(buf[3]) << 8)
        let now = CFAbsoluteTimeGetCurrent()

        lock.lock()
        if now - lastPacketTime > 1.0 {
            // stream (re)started: forget old sequence + stale prebuffer
            lastSeq = nil
            prebuffer.removeAll()
            primed = false
        }
        lastPacketTime = now
        if let last = lastSeq {
            let diff = seq &- last
            if diff == 0 || diff >= 0x8000 {
                lock.unlock()
                return
            }
        }
        lastSeq = seq
        lock.unlock()

        let frames = (n - 4) / 4
        guard frames > 0, frames <= 1024 else { return }
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = pcm.floatChannelData else { return }
        pcm.frameLength = AVAudioFrameCount(frames)
        let left = channels[0]
        let right = channels[1]

        var sumSq: Float = 0
        buf.withUnsafeBytes { raw in
            for i in 0..<frames {
                let o = 4 + i * 4
                let l = Int16(bitPattern: UInt16(raw[o]) | (UInt16(raw[o + 1]) << 8))
                let r = Int16(bitPattern: UInt16(raw[o + 2]) | (UInt16(raw[o + 3]) << 8))
                let lf = Float(l) / 32768.0
                let rf = Float(r) / 32768.0
                left[i] = lf
                right[i] = rf
                sumSq += lf * lf + rf * rf
            }
        }

        if mode == 1 || mode == 2 {
            let rms = (sumSq / Float(frames * 2)).squareRoot()
            updateHaptic(rms)
        }
        if (mode == 0 || mode == 2) && !muted {
            enqueue(pcm)
        }
    }

    private func updateHaptic(_ rms: Float) {
        let target = min(1.0, rms * 4.0)
        if target > level {
            level = target                      // fast attack
        } else {
            level = level * 0.85 + target * 0.15 // slower release
        }
        counter += 1
        if counter % 2 == 0 {
            haptics?.analog(id: AudioReceiver.hapticId, magnitude: level)
        }
    }

    private func enqueue(_ pcm: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if !primed {
            prebuffer.append(pcm)
            if prebuffer.count >= jitterPackets {
                primed = true
                let ready = prebuffer
                prebuffer.removeAll()
                for b in ready { scheduleLocked(b) }
            }
            return
        }
        if queued >= maxQueued { return } // bound latency: drop instead of piling up
        scheduleLocked(pcm)
    }

    private func scheduleLocked(_ pcm: AVAudioPCMBuffer) {
        queued += 1
        player.scheduleBuffer(pcm, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.packetPlayed()
        }
    }

    private func packetPlayed() {
        lock.lock()
        queued = max(0, queued - 1)
        if queued == 0 { primed = false } // underrun: rebuild the jitter buffer
        lock.unlock()
    }
}

// MARK: - Motion (steering angle)

final class MotionStreamHandler: NSObject, FlutterStreamHandler {
    private let manager = CMMotionManager()

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        guard manager.isDeviceMotionAvailable else {
            return FlutterError(code: "UNAVAILABLE", message: "Device motion is not available", details: nil)
        }
        manager.deviceMotionUpdateInterval = 1.0 / 100.0
        manager.startDeviceMotionUpdates(to: OperationQueue.main) { motion, _ in
            guard let g = motion?.gravity else { return }
            // Angle of the gravity vector in the screen plane: rotating the phone
            // like a steering wheel changes it one-to-one, in any landscape side.
            events(atan2(g.y, g.x))
        }
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        manager.stopDeviceMotionUpdates()
        return nil
    }
}

// MARK: - Bridge

final class NativeBridge {
    let haptics = HapticsManager()
    let audio = AudioReceiver()
    let motion = MotionStreamHandler()

    private let hapticsChannel: FlutterMethodChannel
    private let audioChannel: FlutterMethodChannel
    private let motionChannel: FlutterEventChannel

    init(messenger: FlutterBinaryMessenger) {
        hapticsChannel = FlutterMethodChannel(name: "psctl/haptics", binaryMessenger: messenger)
        audioChannel = FlutterMethodChannel(name: "psctl/audio", binaryMessenger: messenger)
        motionChannel = FlutterEventChannel(name: "psctl/motion", binaryMessenger: messenger)
        audio.haptics = haptics

        hapticsChannel.setMethodCallHandler { [weak self] call, result in
            self?.handleHaptics(call, result)
        }
        audioChannel.setMethodCallHandler { [weak self] call, result in
            self?.handleAudio(call, result)
        }
        motionChannel.setStreamHandler(motion)
    }

    private func num(_ args: [String: Any], _ key: String, _ fallback: Double) -> Double {
        return (args[key] as? NSNumber)?.doubleValue ?? fallback
    }

    private func handleHaptics(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "isSupported":
            result(haptics.supported)
        case "tap":
            haptics.tap(intensity: Float(num(args, "intensity", 0.5)),
                        sharpness: Float(num(args, "sharpness", 0.5)))
            result(nil)
        case "analog":
            haptics.analog(id: Int(num(args, "id", 0)),
                           magnitude: Float(num(args, "magnitude", 0)))
            result(nil)
        case "setStrength":
            haptics.strength = Float(max(0, min(1, num(args, "value", 1))))
            result(nil)
        case "stopAll":
            haptics.stopAll()
            result(nil)
        case "restart":
            haptics.restart()
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func handleAudio(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "start":
            let port = UInt16(truncatingIfNeeded: Int(num(args, "port", 5006)))
            let ms = Int(num(args, "bufferMs", 20))
            do {
                try audio.start(port: port, bufferMs: ms)
                result(nil)
            } catch {
                result(FlutterError(code: "AUDIO_START", message: error.localizedDescription, details: nil))
            }
        case "stop":
            audio.stop()
            result(nil)
        case "setVolume":
            audio.setVolume(Float(num(args, "value", 1)))
            result(nil)
        case "setMode":
            audio.setMode(Int(num(args, "mode", 0)))
            result(nil)
        case "setMuted":
            audio.setMuted((args["muted"] as? Bool) ?? false)
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }
}

// MARK: - AppDelegate (Flutter >= 3.41, UIScene lifecycle)

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    private var bridge: NativeBridge?

    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        application.isIdleTimerDisabled = true // keep the screen on while playing
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
        bridge = NativeBridge(messenger: engineBridge.applicationRegistrar.messenger())
    }
}
