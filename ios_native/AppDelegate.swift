import Flutter
import UIKit
import CoreHaptics
import CoreMotion
import AVFoundation
import Network
import Darwin

// =====================================================================
// PSController native bridge - USB only (single file, already part of the
// Xcode target so no project.pbxproj changes are needed).
//
// The phone is the TCP *server*; the PC reaches it through
// `pymobiledevice3 usbmux forward` (usbmuxd tunnel over the USB cable).
//
// Channels:
//   psctl/usb     (MethodChannel): start, stop, send, isConnected
//                  native -> Dart: stateChanged(Bool)
//   psctl/haptics (MethodChannel): isSupported, tap, analog, setStrength,
//                                  stopAll, restart
//   psctl/audio   (MethodChannel): start, stop, setVolume, setMode, setMuted
//   psctl/motion  (EventChannel) : stream of gravity angle (radians)
//
// Control port 5005 (phone -> PC): 20-byte input packets, 4-byte control packets.
// Audio port   5006 (PC -> phone): exactly 964-byte frames
//   u8 magic 0xA1 | u8 format 0x01 (48 kHz, stereo, s16le) | u16 seq (LE) | 960 B PCM
// =====================================================================

/// TCP parameters shared by every connection: Nagle disabled + fast dead-peer detection.
private func makeTcpParameters() -> NWParameters {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = true
    tcp.keepaliveIdle = 2
    tcp.keepaliveInterval = 1
    tcp.keepaliveCount = 3
    let params = NWParameters(tls: nil, tcp: tcp)
    params.allowLocalEndpointReuse = true
    return params
}

// MARK: - USB control listener (TCP :5005)

final class UsbControlListener {
    private let queue = DispatchQueue(label: "psctl.usb", qos: .userInteractive)
    private var listener: NWListener?
    private var listenerPort: UInt16 = 0
    private var connection: NWConnection?
    private var connected = false
    private var wantRunning = false
    private var inflight = 0
    private let maxInflight = 6

    /// Called on the main thread whenever the connection state changes.
    var onStateChange: ((Bool) -> Void)?

    var isConnectedNow: Bool {
        return queue.sync { connected }
    }

    // MARK: lifecycle

    func start(port: UInt16) {
        queue.async {
            self.wantRunning = true
            self.startLocked(port: port)
        }
    }

    func stop() {
        queue.async {
            self.wantRunning = false
            self.teardownListener()
            if let c = self.connection {
                self.connection = nil
                c.cancel()
            }
            self.inflight = 0
            self.setConnected(false)
        }
    }

    private func startLocked(port: UInt16) {
        if listener != nil && listenerPort == port { return } // already starting / ready
        teardownListener()
        listenerPort = port
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        do {
            let l = try NWListener(using: makeTcpParameters(), on: nwPort)
            l.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self = self, let l = l, self.listener === l else { return }
                switch state {
                case .failed, .cancelled:
                    self.listener = nil
                    l.cancel()
                    self.scheduleRestart()
                default:
                    break
                }
            }
            listener = l
            l.start(queue: queue)
        } catch {
            listener = nil
            scheduleRestart()
        }
    }

    private func teardownListener() {
        if let l = listener {
            listener = nil
            l.cancel()
        }
    }

    private func scheduleRestart() {
        queue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self, self.wantRunning, self.listener == nil else { return }
            self.startLocked(port: self.listenerPort)
        }
    }

    // MARK: connection handling

    private func accept(_ conn: NWConnection) {
        if case .hostPort(let host, _) = conn.endpoint {
            let ip = "\(host)"
            if !ip.hasPrefix("127.0.0.1") && !ip.hasPrefix("::1") {
                conn.cancel()
                return
            }
        }
        // Only one control connection at a time: the newest one wins.
        if let old = connection {
            connection = nil
            old.cancel()
        }
        connection = conn
        inflight = 0
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self = self, let conn = conn else { return }
            switch state {
            case .ready:
                if self.connection === conn { self.setConnected(true) }
            case .failed, .cancelled:
                self.connectionEnded(conn)
            default:
                break
            }
        }
        conn.start(queue: queue)
        drain(conn)
    }

    /// The PC never sends data on this channel; reading is only used to notice EOF/reset.
    private func drain(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 256) { [weak self, weak conn] _, _, isComplete, error in
            guard let self = self, let conn = conn else { return }
            if error != nil || isComplete {
                self.connectionEnded(conn)
                conn.cancel()
                return
            }
            self.drain(conn)
        }
    }

    private func connectionEnded(_ conn: NWConnection) {
        guard connection === conn else { return } // an older, already replaced connection
        connection = nil
        inflight = 0
        setConnected(false)
    }

    private func setConnected(_ value: Bool) {
        guard connected != value else { return }
        connected = value
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(value)
        }
    }

    // MARK: sending

    /// Sends a packet to the PC. Nothing is sent unless a PC connection is active.
    func send(_ data: Data) {
        queue.async {
            guard self.connected, let c = self.connection else { return }
            // Input state packets (20 bytes) are superseded by the next one: when the
            // link stalls, drop them instead of building a backlog.
            if data.count == 20 && self.inflight >= self.maxInflight { return }
            self.inflight += 1
            c.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let self = self else { return }
                self.inflight = max(0, self.inflight - 1)
                if error != nil {
                    self.connectionEnded(c)
                    c.cancel()
                }
            })
        }
    }
}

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

// MARK: - Audio receiver (TCP :5006 -> AVAudioEngine) with audio-to-haptic option

final class AudioReceiver {
    static let hapticId = 100
    static let frameBytes = 964      // 4 header + 960 PCM (240 frames * 2 ch * 2 bytes)
    static let maxQueued = 10         // max 4 x 5 ms of audio waiting to be played

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private var attached = false
    private var observer: NSObjectProtocol?

    // Network state (netQueue only)
    private let netQueue = DispatchQueue(label: "psctl.audio.net", qos: .userInteractive)
    private var listener: NWListener?
    private var listenerPort: UInt16 = 0
    private var connection: NWConnection?
    private var wantRunning = false

    // Playback state (guarded by `lock`: touched by netQueue and the audio thread)
    private let lock = NSLock()
    private var queued = 0
    private var primed = false
    private var prebuffer: [AVAudioPCMBuffer] = []
    private var jitterPackets = 2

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

    /// Idempotent: safe to call again with the same port (e.g. when the app returns to the foreground).
    func start(port: UInt16, bufferMs: Int) throws {
        // Keep at least one slot of headroom below maxQueued, otherwise every packet would be dropped.
        jitterPackets = max(1, min(AudioReceiver.maxQueued - 1, bufferMs / 5))

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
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
        if !engine.isRunning { try engine.start() }
        player.volume = muted ? 0 : volume
        if !player.isPlaying { player.play() }

        netQueue.async {
            self.wantRunning = true
            self.startListenerLocked(port: port)
        }
    }

    func stop() {
        netQueue.async {
            self.wantRunning = false
            if let l = self.listener {
                self.listener = nil
                l.cancel()
            }
            if let c = self.connection {
                self.connection = nil
                c.cancel()
            }
        }
        player.stop()
        if engine.isRunning { engine.stop() }
        haptics?.analog(id: AudioReceiver.hapticId, magnitude: 0)
    }

    private func restartEngine() {
        resetPlaybackState()
        do {
            try engine.start()
            player.play()
        } catch {
            // will be retried on the next configuration change
        }
    }

    private func resetPlaybackState() {
        lock.lock()
        queued = 0
        primed = false
        prebuffer.removeAll()
        lock.unlock()
    }

    // MARK: TCP listener (netQueue)

    private func startListenerLocked(port: UInt16) {
        if listener != nil && listenerPort == port { return } // already starting / ready
        if let l = listener {
            listener = nil
            l.cancel()
        }
        listenerPort = port
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        do {
            let l = try NWListener(using: makeTcpParameters(), on: nwPort)
            l.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self = self, let l = l, self.listener === l else { return }
                switch state {
                case .failed, .cancelled:
                    self.listener = nil
                    l.cancel()
                    self.scheduleRestart()
                default:
                    break
                }
            }
            listener = l
            l.start(queue: netQueue)
        } catch {
            listener = nil
            scheduleRestart()
        }
    }

    private func scheduleRestart() {
        netQueue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self, self.wantRunning, self.listener == nil else { return }
            self.startListenerLocked(port: self.listenerPort)
        }
    }

    private func accept(_ conn: NWConnection) {
         if case .hostPort(let host, _) = conn.endpoint {
            let ip = "\(host)"
            if !ip.hasPrefix("127.0.0.1") && !ip.hasPrefix("::1") {
                conn.cancel()
                return
            }
         } 
        if let old = connection {
            connection = nil
            old.cancel()
        }
        connection = conn
        resetPlaybackState()
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self = self, let conn = conn else { return }
            switch state {
            case .failed, .cancelled:
                self.dropConnection(conn)
            default:
                break
            }
        }
        conn.start(queue: netQueue)
        receiveFrame(conn)
    }

    private func dropConnection(_ conn: NWConnection) {
        if connection === conn { connection = nil }
        conn.cancel()
        haptics?.analog(id: AudioReceiver.hapticId, magnitude: 0)
    }

    /// Reads exactly one 964-byte frame, then schedules the next read.
    private func receiveFrame(_ conn: NWConnection) {
        conn.receive(
            minimumIncompleteLength: AudioReceiver.frameBytes,
            maximumLength: AudioReceiver.frameBytes
        ) { [weak self, weak conn] data, _, isComplete, error in
            guard let self = self, let conn = conn else { return }
            guard self.connection === conn else {
                conn.cancel()
                return
            }
            if let data = data, data.count == AudioReceiver.frameBytes {
                if !self.process(data) {
                    // header mismatch = stream out of sync: drop it, the PC reconnects
                    self.dropConnection(conn)
                    return
                }
            } else if let data = data, !data.isEmpty {
                self.dropConnection(conn) // truncated frame at EOF
                return
            }
            if error != nil || isComplete {
                self.dropConnection(conn)
                return
            }
            self.receiveFrame(conn)
        }
    }

    // MARK: frame processing

    /// Returns false when the frame header is invalid.
    private func process(_ data: Data) -> Bool {
        let frames = (AudioReceiver.frameBytes - 4) / 4 // 240
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = pcm.floatChannelData else { return true }
        pcm.frameLength = AVAudioFrameCount(frames)
        let left = channels[0]
        let right = channels[1]

        var valid = false
        var sumSq: Float = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard raw.count == AudioReceiver.frameBytes, raw[0] == 0xA1, raw[1] == 0x01 else { return }
            valid = true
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
        if !valid { return false }

        if mode == 1 || mode == 2 {
            let rms = (sumSq / Float(frames * 2)).squareRoot()
            updateHaptic(rms)
        }
        if (mode == 0 || mode == 2) && !muted {
            enqueue(pcm)
        }
        return true
    }

    private func updateHaptic(_ rms: Float) {
        let target = min(1.0, rms * 4.0)
        if target > level {
            level = target                       // fast attack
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
        // Bound latency (and CPU contention with CoreHaptics): drop instead of piling up.
        if queued >= AudioReceiver.maxQueued { return }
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
            events([
                "roll": atan2(g.y, g.x),
                "pitch": atan2(-g.z, hypot(g.x, g.y)),
            ])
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
    let usb = UsbControlListener()
    let haptics = HapticsManager()
    let audio = AudioReceiver()
    let motion = MotionStreamHandler()

    private let usbChannel: FlutterMethodChannel
    private let hapticsChannel: FlutterMethodChannel
    private let audioChannel: FlutterMethodChannel
    private let motionChannel: FlutterEventChannel

    init(messenger: FlutterBinaryMessenger) {
        usbChannel = FlutterMethodChannel(name: "psctl/usb", binaryMessenger: messenger)
        hapticsChannel = FlutterMethodChannel(name: "psctl/haptics", binaryMessenger: messenger)
        audioChannel = FlutterMethodChannel(name: "psctl/audio", binaryMessenger: messenger)
        motionChannel = FlutterEventChannel(name: "psctl/motion", binaryMessenger: messenger)
        audio.haptics = haptics

        usb.onStateChange = { [weak self] connected in
            self?.usbChannel.invokeMethod("stateChanged", arguments: connected)
        }
        usbChannel.setMethodCallHandler { [weak self] call, result in
            self?.handleUsb(call, result)
        }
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

    private func handleUsb(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "start":
            usb.start(port: UInt16(truncatingIfNeeded: Int(num(args, "port", 5005))))
            result(nil)
        case "stop":
            usb.stop()
            result(nil)
        case "isConnected":
            result(usb.isConnectedNow)
        case "send":
            if let typed = call.arguments as? FlutterStandardTypedData {
                usb.send(typed.data)
            }
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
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
            let ms = Int(num(args, "bufferMs", 10))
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
        application.isIdleTimerDisabled = true // keep the screen on: iOS suspends listeners in the background
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
        bridge = NativeBridge(messenger: engineBridge.applicationRegistrar.messenger())
    }
}
