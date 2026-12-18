import Darwin
import Dispatch
import Foundation
import IOKit
import IOKit.serial

/// A scanner on a USB serial port (`/dev/cu.*`).
///
/// 115200 baud, 8N1, raw, no flow control, opened exclusively (`flock` and `TIOCEXCL`). Bytes are read by a
/// dispatch source on a private serial queue and framed into lines there; every file-descriptor
/// operation happens on that queue. Unplugging the scanner ends the stream with `.disconnected`
/// and a reason.
public final class SerialTransport: Transport, @unchecked Sendable {
    // @unchecked: all mutable state below is touched only on `queue`.
    public let endpoint: String
    public let path: String
    public let events: AsyncStream<TransportEvent>
    private let continuation: AsyncStream<TransportEvent>.Continuation
    private let queue: DispatchQueue
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var framer = LineFramer()
    private var finished = false

    /// - Parameters:
    ///   - path: the callout device, e.g. `/dev/cu.usbmodem5101`. Use `SerialTransport.scanners()`
    ///     to find it; the number follows the USB socket, not the scanner.
    ///   - endpoint: capture label; defaults to `usb://<device name>`.
    public init(path: String, endpoint: String? = nil) {
        self.path = path
        self.endpoint = endpoint ?? "usb://" + (path as NSString).lastPathComponent
        self.queue = DispatchQueue(label: "MacSDS.SerialTransport")
        (events, continuation) = AsyncStream.makeStream()
    }

    deinit {
        if fd >= 0 { Darwin.close(fd) }
    }

    public func open() async throws {
        try await onQueue { try self.openOnQueue() }
    }

    public func send(_ line: String) async throws {
        try TransportError.checkCommand(line)
        try await onQueue { try self.writeOnQueue(Array((line + "\r").utf8)) }
    }

    public func close() async {
        try? await onQueue { self.finish(reason: nil) }
    }

    // MARK: Queue-confined work

    private func onQueue<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async { cont.resume(with: Result { try body() }) }
        }
    }

    private func openOnQueue() throws {
        guard fd < 0, !finished else { throw TransportError.alreadyOpen }
        let descriptor = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard descriptor >= 0 else { throw TransportError.openFailed("\(path): \(Self.errnoText())") }
        do {
            // Two guards against a second user of the port: an advisory lock, which every MacSDS
            // instance (and most serial tools) honours, and TIOCEXCL, which the kernel enforces on
            // real devices (it did not stop a second open of a pseudo-terminal in our tests).
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                throw TransportError.openFailed("\(path) is in use by another program")
            }
            guard ioctl(descriptor, TIOCEXCL) == 0 else {
                throw TransportError.openFailed("\(path) is in use (\(Self.errnoText()))")
            }
            var settings = termios()
            guard tcgetattr(descriptor, &settings) == 0 else { throw TransportError.openFailed(Self.errnoText()) }
            cfmakeraw(&settings)
            settings.c_cflag |= tcflag_t(CS8 | CREAD | CLOCAL)
            settings.c_cflag &= ~tcflag_t(PARENB | CSTOPB | CRTSCTS)
            settings.c_iflag &= ~tcflag_t(IXON | IXOFF | IXANY)
            Self.setControlCharacter(&settings, VMIN, 1)
            Self.setControlCharacter(&settings, VTIME, 0)
            cfsetispeed(&settings, speed_t(B115200))
            cfsetospeed(&settings, speed_t(B115200))
            guard tcsetattr(descriptor, TCSANOW, &settings) == 0 else {
                throw TransportError.openFailed("cannot configure \(path): \(Self.errnoText())")
            }
            tcflush(descriptor, TCIOFLUSH)
        } catch {
            Darwin.close(descriptor)
            throw error
        }

        fd = descriptor
        let readSource = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        readSource.setEventHandler { [weak self] in self?.readAvailable() }
        readSource.setCancelHandler { Darwin.close(descriptor) }
        source = readSource
        readSource.resume()
        continuation.yield(.connected)
    }

    private func readAvailable() {
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                for output in framer.append(buffer[0..<count]) {
                    switch output {
                    case let .line(text): continuation.yield(.line(text))
                    case let .overflow(dropped): continuation.yield(.lineOverflow(discardedBytes: dropped))
                    }
                }
            } else if count == 0 {
                finish(reason: "the scanner closed the port (unplugged or switched off)")
                return
            } else if errno == EAGAIN || errno == EINTR {
                return
            } else {
                finish(reason: "read failed: \(Self.errnoText())")
                return
            }
        }
    }

    private func writeOnQueue(_ bytes: [UInt8]) throws {
        guard fd >= 0, !finished else { throw TransportError.notOpen }
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if written > 0 {
                offset += written
            } else if written < 0, errno == EAGAIN || errno == EINTR {
                var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&poller, 1, 1000) > 0 else { throw TransportError.writeFailed("port not writable") }
            } else {
                let why = Self.errnoText()
                finish(reason: "write failed: \(why)")
                throw TransportError.writeFailed(why)
            }
        }
    }

    private func finish(reason: String?) {
        guard !finished else { return }
        finished = true
        if let source {
            source.cancel()  // its cancel handler closes the descriptor
        } else if fd >= 0 {
            Darwin.close(fd)
        }
        source = nil
        fd = -1
        continuation.yield(.disconnected(reason: reason))
        continuation.finish()
    }

    private static func errnoText() -> String { String(cString: strerror(errno)) }

    private static func setControlCharacter(_ settings: inout termios, _ index: Int32, _ value: cc_t) {
        withUnsafeMutableBytes(of: &settings.c_cc) { $0[Int(index)] = value }
    }
}

// MARK: - Discovery

extension SerialTransport {
    /// Uniden's USB vendor ID (verified on the test SDS100).
    public static let unidenVendorID = 0x1965

    /// A USB serial port the system can see.
    public struct Port: Sendable, Equatable {
        public var path: String
        public var vendorID: Int?
        public var productID: Int?
        public var productName: String?
        public var locationID: Int?

        public init(path: String, vendorID: Int? = nil, productID: Int? = nil, productName: String? = nil,
                    locationID: Int? = nil) {
            self.path = path
            self.vendorID = vendorID
            self.productID = productID
            self.productName = productName
            self.locationID = locationID
        }

        public var isUniden: Bool { vendorID == SerialTransport.unidenVendorID }

        /// The model, from the USB product name: `SDS100 Serial Port` -> `SDS100`. Not from the product
        /// ID: the SDS100 and the SDS200 both use 0x001A in serial mode (seen on the test scanners,
        /// 2026-12-17; the SDS200 on its micro USB port). `MDL` after connecting is the authority.
        public var knownModel: String? {
            guard isUniden, let name = productName else { return nil }
            return name.split(separator: " ").first.map(String.init).flatMap { word in
                word.wholeMatch(of: /SDS\d{3}[A-Z]*/) != nil ? word : nil
            }
        }
    }

    /// Every serial port, with USB details where it has a USB parent.
    public static func allPorts() -> [Port] {
        guard let matching = IOServiceMatching(kIOSerialBSDServiceValue) as NSMutableDictionary? else { return [] }
        matching[kIOSerialBSDTypeKey] = kIOSerialBSDAllTypes
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var ports: [Port] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let path = property(service, kIOCalloutDeviceKey, searchParents: false) as? String else { continue }
            ports.append(Port(
                path: path,
                vendorID: (property(service, "idVendor") as? NSNumber)?.intValue,
                productID: (property(service, "idProduct") as? NSNumber)?.intValue,
                productName: property(service, "USB Product Name") as? String,
                locationID: (property(service, "locationID") as? NSNumber)?.intValue))
        }
        return ports.sorted { $0.path < $1.path }
    }

    /// Serial ports that belong to a Uniden device.
    public static func scanners() -> [Port] { allPorts().filter(\.isUniden) }

    private static func property(_ service: io_object_t, _ key: String, searchParents: Bool = true) -> Any? {
        let options = searchParents ? IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents) : 0
        return IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault, options)
    }
}
