import SwiftUI
import AVFoundation
import Security
import UIKit

private struct Packet: Decodable {
    struct Peer: Decodable, Identifiable { let id: String; let name: String }
    let type: String
    let id: String?
    let peers: [Peer]?
    let speaker: String?
}

enum Vault {
    static func read() -> String {
        let q: [String: Any] = [kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:"eu.simplexsmp.togetherradio",
            kSecAttrAccount as String:"pairing",kSecReturnData as String:true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result)==errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data:data,encoding:.utf8) ?? ""
    }
    static func save(_ value: String) {
        let q: [String: Any] = [kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:"eu.simplexsmp.togetherradio",kSecAttrAccount as String:"pairing"]
        SecItemDelete(q as CFDictionary)
        var item = q
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary,nil)
    }
}

final class VoiceEngine {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let wire = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:true)!
    let playback = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
    var tapped = false
    var pending = 0

    func start(onFrame: @escaping (Data) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord,mode:.voiceChat,options:[.defaultToSpeaker,.allowBluetoothHFP])
        try session.setActive(true)
        engine.attach(player)
        engine.connect(player,to:engine.mainMixerNode,format:playback)
        let input = engine.inputNode
        let format = input.outputFormat(forBus:0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from:format,to:wire) else {
            throw NSError(domain:"Radio",code:1,userInfo:[NSLocalizedDescriptionKey:"Kein gültiger Mikrofoneingang"])
        }
        let target = wire
        input.installTap(onBus:0,bufferSize:960,format:format) { buffer,_ in
            let count = AVAudioFrameCount(ceil(Double(buffer.frameLength)*16000/format.sampleRate))+16
            guard let out = AVAudioPCMBuffer(pcmFormat:target,frameCapacity:count) else { return }
            var consumed = false
            var error: NSError?
            converter.convert(to:out,error:&error) { _,status in
                if consumed { status.pointee = .noDataNow; return nil }
                consumed = true; status.pointee = .haveData; return buffer
            }
            guard error == nil, out.frameLength > 0, let ptr = out.int16ChannelData?[0] else { return }
            onFrame(Data(bytes:ptr,count:Int(out.frameLength)*2))
        }
        tapped = true
        engine.prepare()
        try engine.start()
        player.play()
    }
    func play(_ data: Data) {
        guard data.count > 0, data.count % 2 == 0, data.count <= 8192, pending < 12,
              let buffer = AVAudioPCMBuffer(pcmFormat:playback,frameCapacity:AVAudioFrameCount(data.count/2)),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = buffer.frameCapacity
        data.withUnsafeBytes { raw in
            for i in 0..<Int(buffer.frameLength) {
                let v = raw.loadUnaligned(fromByteOffset:i*2,as:Int16.self)
                samples[i] = Float(Int16(littleEndian:v))/32768
            }
        }
        pending += 1
        player.scheduleBuffer(buffer) { [weak self] in
            DispatchQueue.main.async { if let self { self.pending = max(0,self.pending-1) } }
        }
        if !player.isPlaying { player.play() }
    }
    func stop() {
        if tapped { engine.inputNode.removeTap(onBus:0); tapped = false }
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
    }
}

@MainActor final class Radio: ObservableObject {
    @Published var address = UserDefaults.standard.string(forKey:"address") ?? ""
    @Published var name = UserDefaults.standard.string(forKey:"name") ?? ""
    @Published var key = Vault.read()
    @Published var localTest = UserDefaults.standard.bool(forKey:"localTest")
    @Published var keepAwake = false
    @Published private(set) var status = "Nicht verbunden"
    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published private(set) var partner = ""
    @Published private(set) var speaking = false
    @Published private(set) var receiving = false
    @Published private(set) var pressed = false
    @Published private(set) var activity: [String] = []
    private var socket: URLSessionWebSocketTask?
    private var reader: Task<Void,Never>?
    private var writer: Task<Void,Never>?
    private var output: AsyncStream<URLSessionWebSocketTask.Message>.Continuation?
    private var retry: Task<Void,Never>?
    private var timeout: Task<Void,Never>?
    private var engine: VoiceEngine?
    private var sessionID = UUID()
    private var myID = ""
    private var desired = false
    private var foreground = true
    private var observers: [NSObjectProtocol] = []

    init() {
        for event in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
            let token = NotificationCenter.default.addObserver(forName:event,object:nil,queue:.main) { [weak self] note in
                if note.name == AVAudioSession.interruptionNotification,
                   note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                    Task { @MainActor in self?.interrupted() }
                } else if note.name == AVAudioSession.routeChangeNotification,
                          note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    Task { @MainActor in self?.interrupted() }
                }
            }
            observers.append(token)
        }
    }
    func log(_ text: String) {
        activity.insert(Date.now.formatted(date:.omitted,time:.shortened)+" · "+text,at:0)
        if activity.count > 30 { activity.removeLast() }
    }
    func save() {
        UserDefaults.standard.set(address,forKey:"address")
        UserDefaults.standard.set(name,forKey:"name")
        UserDefaults.standard.set(localTest,forKey:"localTest")
        Vault.save(key)
    }
    func scene(_ active: Bool) {
        foreground = active
        UIApplication.shared.isIdleTimerDisabled = active && keepAwake && connected
        if !active { release() }
        else if desired && !connected && !connecting { connect() }
    }
    func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = foreground && keepAwake && connected
    }
    func connect() {
        guard !connected && !connecting else { return }
        guard let url = URL(string:address.trimmingCharacters(in:.whitespacesAndNewlines)),
              url.host != nil, url.user == nil, url.password == nil,
              url.scheme == "wss" || (localTest && url.scheme == "ws"),
              key.count >= 16, !name.trimmingCharacters(in:.whitespaces).isEmpty else {
            status = "Serveradresse (wss://), Name und Kopplungsschlüssel prüfen."
            return
        }
        save()
        desired = true; connecting = true; status = "Verbindung wird aufgebaut …"
        let generation = UUID()
        sessionID = generation
        retry?.cancel()
        reader = Task { [weak self] in
            guard let self else { return }
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard self.sessionID == generation, !Task.isCancelled else { return }
            guard allowed else { self.desired = false; self.reset("Mikrofonzugriff fehlt"); return }
            let ws = URLSession.shared.webSocketTask(with:url)
            self.socket = ws
            let stream = AsyncStream<URLSessionWebSocketTask.Message>.makeStream(bufferingPolicy:.bufferingNewest(64))
            self.output = stream.continuation
            ws.resume()
            self.writer = Task { [weak self] in
                do { for await item in stream.stream { try await ws.send(item) } }
                catch { self?.failed(generation,error) }
            }
            self.command(["type":"join","name":self.name,"token":self.key])
            self.timeout = Task { [weak self] in
                try? await Task.sleep(for:.seconds(12))
                guard !Task.isCancelled, let self, self.sessionID == generation, !self.connected else { return }
                self.failed(generation,NSError(domain:"Radio",code:2,userInfo:[NSLocalizedDescriptionKey:"Zeitüberschreitung"]))
            }
            do {
                while !Task.isCancelled {
                    let msg = try await ws.receive()
                    guard self.sessionID == generation else { return }
                    switch msg {
                    case .string(let s):
                        if let packet = try? JSONDecoder().decode(Packet.self,from:Data(s.utf8)) {
                            try self.handle(packet,generation)
                        }
                    case .data(let data):
                        if self.connected { self.engine?.play(data) }
                    @unknown default: break
                    }
                }
            } catch { self.failed(generation,error) }
        }
    }
    private func handle(_ p: Packet,_ generation: UUID) throws {
        switch p.type {
        case "welcome":
            guard !connected else { return }
            myID = p.id ?? ""
            let audio = VoiceEngine()
            engine = audio
            try audio.start { [weak self] data in
                Task { @MainActor in
                    guard let self, self.sessionID == generation, self.speaking, self.pressed else { return }
                    self.output?.yield(.data(data))
                }
            }
            connecting = false; connected = true; timeout?.cancel()
            status = "Empfangsbereit"; updateIdleTimer(); log("Funkkanal verbunden")
        case "state":
            let previous = partner
            partner = p.peers?.first(where:{$0.id != myID})?.name ?? ""
            if partner != previous { log(partner.isEmpty ? "Partner offline" : partner+" ist online") }
            receiving = p.speaker != nil && p.speaker != myID
            if p.speaker != myID && speaking { speaking = false }
            status = receiving ? partner+" spricht" : speaking ? "Du sendest" : "Empfangsbereit"
        case "granted":
            if pressed { speaking = true; status = "Du sendest"; UIImpactFeedbackGenerator(style:.medium).impactOccurred() }
            else { command(["type":"stop"]) }
        case "busy":
            speaking = false; pressed = false; status = "Kanal belegt"
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        default: break
        }
    }
    private func command(_ value: [String:String]) {
        guard let data = try? JSONEncoder().encode(value), let text = String(data:data,encoding:.utf8) else { return }
        output?.yield(.string(text))
    }
    func press() {
        guard connected, !partner.isEmpty, !pressed, !receiving else { return }
        pressed = true
        command(["type":"start"])
    }
    func release() {
        guard pressed || speaking else { return }
        pressed = false; speaking = false
        command(["type":"stop"])
    }
    func disconnect() {
        desired = false; retry?.cancel()
        reset("Nicht verbunden")
        log("Verbindung beendet")
    }
    private func interrupted() {
        guard connected || connecting else { return }
        reset("Audio unterbrochen – erneut verbinden")
        log("Audio unterbrochen")
        if foreground && desired { scheduleRetry() }
    }
    private func failed(_ generation: UUID,_ error: Error) {
        guard sessionID == generation else { return }
        let denied = socket?.closeCode == .policyViolation
        if denied { desired = false }
        let message = denied ? "Kopplung abgelehnt / Kanal voll" : "Verbindung unterbrochen"
        reset(message); log(message)
        if desired && foreground { scheduleRetry() }
    }
    private func scheduleRetry() {
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for:.seconds(4))
            guard !Task.isCancelled, let self, self.desired, self.foreground else { return }
            self.connect()
        }
    }
    private func reset(_ message: String) {
        sessionID = UUID()
        release()
        output?.finish(); output = nil
        socket?.cancel(with:.goingAway,reason:nil); socket = nil
        reader?.cancel(); writer?.cancel(); timeout?.cancel()
        engine?.stop(); engine = nil
        connecting = false; connected = false; pressed = false; speaking = false; receiving = false
        partner = ""; status = message; updateIdleTimer()
    }
}
