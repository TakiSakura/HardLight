import Foundation
import Darwin
import QuartzCore

/// Wired metric stream for the spatial mode only. No process or socket is
/// created until start(). Both callbacks run on the serial receiver queue.
/// The frame callback should enqueue the latest packet and return promptly.
final class SpatialUSB: @unchecked Sendable {
    private let queue = DispatchQueue(label: "HardLight.Spatial.USB", qos: .userInitiated)
    private let gate = NSLock()
    private var active: Link?

    func start(seconds: Int = 120, frame: @escaping (Data, Double, FrameTime) -> Void,
               ended: @escaping (String) -> Void) {
        let link = Link(seconds: seconds == 0 ? 0 : min(120, max(10, seconds)), frame: frame, ended: ended)
        gate.lock()
        active?.cancel()
        active = link
        queue.async { [weak self] in
            let message: String
            do { message = try link.receive() }
            catch { message = error.localizedDescription }
            link.closeSocket()
            // Drop obsolete completions after stop() or a newer start().
            guard let self else { return }
            self.gate.lock()
            let current = self.active === link
            if current { self.active = nil }
            self.gate.unlock()
            if current { link.ended(message) }
        }
        gate.unlock()
    }

    func stop() {
        gate.lock()
        active?.cancel()
        active = nil
        gate.unlock()
    }

    deinit { stop() }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private final class Link: @unchecked Sendable {
        let seconds: Int
        let frame: (Data, Double, FrameTime) -> Void
        let ended: (String) -> Void
        private let lock = NSLock()
        private var cancelled = false
        private var child: Process?
        private var fd: Int32 = -1
        private let wake = DispatchSemaphore(value: 0)
        private let interrupted = Failure("Spatial stream stopped.")
        private let disconnected = Failure("iPhone stream interrupted. Check the USB cable and unlock your iPhone.")

        init(seconds: Int, frame: @escaping (Data, Double, FrameTime) -> Void, ended: @escaping (String) -> Void) {
            self.seconds = seconds
            self.frame = frame
            self.ended = ended
        }

        func cancel() {
            lock.lock()
            cancelled = true
            // Only the reader closes the descriptor. shutdown wakes a
            // blocked recv without risking reuse of its descriptor number.
            if fd >= 0 { _ = Darwin.shutdown(fd, SHUT_RDWR) }
            if let child, child.isRunning { child.terminate() }
            lock.unlock()
            wake.signal()
        }

        private func check() throws {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { throw interrupted }
        }

        func closeSocket() {
            lock.lock()
            if fd >= 0 { _ = Darwin.close(fd); fd = -1 }
            lock.unlock()
        }

        // Never invoke a shell. The per-launch token goes only in the
        // environment of the devicectl launch command.
        private func deviceCommand(_ args: [String], variables: [String:String] = [:],
                                   failure: String) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            p.arguments = ["devicectl"] + args
            p.environment = ProcessInfo.processInfo.environment.merging(variables) { _, new in new }
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try check()
            do { try p.run() } catch { throw Failure("Cannot start Xcode device tools.") }
            lock.lock()
            child = p
            if cancelled && p.isRunning { p.terminate() }
            lock.unlock()
            p.waitUntilExit()
            lock.lock()
            child = nil
            lock.unlock()
            try check()
            guard p.terminationStatus == 0 else { throw Failure(failure) }
        }

        private func launch(_ key: String) throws -> String {
            let files = FileManager.default
            let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: folder) }
            let url = folder.appendingPathComponent("devices.json")
            try deviceCommand(["list","devices","--timeout","12","-j",url.path],
                              failure: "Cannot list devices. Check Xcode and the iPhone USB connection.")
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String:Any]
            let result = json?["result"] as? [String:Any]
            let devices = result?["devices"] as? [[String:Any]] ?? []
            let candidates = devices.filter { device in
                let hardware = device["hardwareProperties"] as? [String:Any]
                let connection = device["connectionProperties"] as? [String:Any]
                return hardware?["marketingName"] as? String == "iPhone 16 Pro Max"
                    && connection?["transportType"] as? String == "wired"
                    && connection?["pairingState"] as? String == "paired"
            }
            guard candidates.count == 1,
                  let id = candidates[0]["identifier"] as? String,
                  let hardware = candidates[0]["hardwareProperties"] as? [String:Any],
                  let serial = hardware["udid"] as? String, !serial.isEmpty else {
                throw Failure("Connect exactly one paired iPhone 16 Pro Max by USB and unlock it.")
            }
            try deviceCommand(["device","process","launch","--terminate-existing","--device",id,
                               "--timeout","12","io.hardlight.camera.diagnostics.hlc16a"],
                              variables: ["DEVICECTL_CHILD_HL_LIVE":key,
                                          "DEVICECTL_CHILD_HL_METRIC":"1",
                                          "DEVICECTL_CHILD_HL_PRIME":"1",
                                          "DEVICECTL_CHILD_HL_LEAN":"1",
                                          "DEVICECTL_CHILD_HL_SECONDS":String(seconds)],
                              failure: "Cannot launch HardLight Test. Unlock your iPhone and check the test app.")
            return serial
        }

        private func write(_ data: Data) throws {
            try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                var pos = 0
                while pos < raw.count {
                    let n = Darwin.send(fd,raw.baseAddress!.advanced(by: pos),raw.count-pos,0)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw disconnected }
                    pos += n
                }
            }
        }

        private func read(_ bytes: Int) throws -> Data {
            var data = Data(count: bytes)
            try data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                var pos = 0
                while pos < bytes {
                    let n = Darwin.recv(fd,raw.baseAddress!.advanced(by: pos),bytes-pos,0)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw disconnected }
                    pos += n
                }
            }
            return data
        }

        private func mux(_ action: String, _ fields: [String:Any] = [:]) throws -> [String:Any] {
            let failure = Failure("Cannot connect to Apple's USB device service.")
            closeSocket()
            lock.lock()
            if cancelled { lock.unlock(); throw interrupted }
            fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            lock.unlock()
            guard fd >= 0 else { throw failure }
            var yes: Int32 = 1
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            guard setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,socklen_t(MemoryLayout.size(ofValue: yes))) == 0 else { throw failure }
            for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
                guard setsockopt(fd,SOL_SOCKET,option,&timeout,socklen_t(MemoryLayout<timeval>.size)) == 0 else { throw failure }
            }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: "/var/run/usbmuxd".utf8) }
            let status = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard status == 0 else { throw failure }
            try check()
            var request = fields
            request["MessageType"] = action
            request["ClientVersionString"] = "HardLight Test 1.4"
            request["ProgName"] = "HardLight"
            let plist = try PropertyListSerialization.data(fromPropertyList: request,format: .xml,options: 0)
            let words: [UInt32] = [UInt32(16+plist.count),1,8,1]
            var message = words.withUnsafeBytes { Data($0) }
            message.append(plist)
            try write(message)
            let head = try read(16).withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                (0..<4).map { raw.loadUnaligned(fromByteOffset: 4*$0, as: UInt32.self) }
            }
            guard head[0] > 16, head[0] < 1_048_576, head[1] == 1, head[2] == 8, head[3] == 1,
                  let result = try PropertyListSerialization.propertyList(from: read(Int(head[0])-16),
                                      options: [], format: nil) as? [String:Any] else { throw failure }
            return result
        }

        private func connect(_ serial: String) throws {
            for _ in 0..<50 {
                try check()
                let listing = try mux("ListDevices")
                let attached = listing["DeviceList"] as? [[String:Any]] ?? []
                let matches = attached.filter {
                    let props = $0["Properties"] as? [String:Any]
                    return props?["ConnectionType"] as? String == "USB" && props?["SerialNumber"] as? String == serial
                }
                guard matches.count == 1, let id = matches[0]["DeviceID"] as? Int else { throw disconnected }
                let response = try mux("Connect",["DeviceID":id,"PortNumber":Int(UInt16(49236).bigEndian)])
                if response["Number"] as? Int == 0 { return }
                closeSocket()
                if wake.wait(timeout: .now()+0.25) == .success { throw interrupted }
            }
            throw Failure("HardLight Test did not open its USB stream. Check camera access on the iPhone.")
        }

        @discardableResult private func syncClock() throws -> ClockFit {
            var fit=ClockFit()
            let probe = Data([83])
            for _ in 0..<100 {
                let begin=CACurrentMediaTime()
                try write(probe)
                let response=try read(8)
                let end=CACurrentMediaTime()
                fit.probe(begin,response.withUnsafeBytes{$0.loadUnaligned(as:Double.self)},end)
            }
            return fit
        }

        func receive() throws -> String {
            try check()
            let key = (0..<16).map { _ in String(format:"%02x",UInt8.random(in: 0...255)) }.joined()
            let serial = try launch(key)
            try connect(serial)
            try write(Data(key.utf8))
            guard try read(4) == Data("KCF1".utf8) else {
                throw Failure("HardLight Test 1.4 or later is required for the metric stream.")
            }
            let ack = Data([65])
            let base = 1920*1440*3/2 + 256*192*4
            for _ in 0..<3 {
                _ = try read(base)
                try write(ack)
            }
            let sync=try syncClock()
            // One aligned frame contains NV12, Float32 optical Z, four
            // Float32 intrinsics, then UInt8 confidence. No raw frames on disk.
            let size = base + 16 + 256*192
            var count = 0
            while true {
                try check()
                let head = try read(80).withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    (0..<10).map { raw.loadUnaligned(fromByteOffset: 8*$0, as: Double.self) }
                }
                if head[0] < 0 {
                    try syncClock()
                    let text = "Spatial capture complete. \(count) frames received."
                    try write(Data(text.utf8)+Data([0]))
                    guard count > 0 else { throw Failure("No usable RGB-D frames received.") }
                    return text
                }
                guard head[1].isFinite, head[7] == Double(0x34323066), head[8] == 256, head[9] == 192 else {
                    throw Failure("Unexpected RGB-D frame format.")
                }
                let packet = try read(size)
                let received=CACurrentMediaTime()
                try write(ack)
                try check()
                let trace=FrameTime(capture:head[1]+sync.offset,callback:head[2]+sync.offset,
                                    sent:head[3]+sync.offset,received:received,
                                    syncRTT:sync.rtt,sequence:head[0])
                frame(packet,head[1],trace)
                count += 1
            }
        }
    }
}
