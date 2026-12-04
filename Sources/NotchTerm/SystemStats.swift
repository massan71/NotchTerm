import Darwin
import Foundation
import IOKit.ps

/// Una lettura dei parametri vitali del Mac. I valori mancanti (sensore non
/// disponibile, niente batteria…) restano nil e la barra li salta.
struct SystemSnapshot: Equatable {
    /// Uso della CPU, 0…100.
    var cpu: Double?
    /// Memoria in uso e totale, in byte.
    var ramUsed: UInt64?
    var ramTotal: UInt64?
    /// Temperatura media dei core, in °C (Apple Silicon); nil se non leggibile.
    var temperature: Double?
    /// Stato termico di macOS, sempre disponibile: 0 normale … 3 critico.
    var thermalState: Int = 0
    var battery: Int?
    var charging = false
    /// Rete: byte al secondo in entrata e in uscita.
    var netIn: Double?
    var netOut: Double?
    /// Spazio libero sul disco di sistema, in byte.
    var diskFree: UInt64?
    /// Carico medio dell'ultimo minuto.
    var load: Double?
}

/// Legge i parametri vitali. Le misure "a differenza" (CPU, rete) servono due
/// letture: la prima volta restano nil.
final class SystemStats {
    private var lastCPU: (busy: UInt64, total: UInt64)?
    private var lastNet: (rx: UInt64, tx: UInt64, at: Date)?
    private lazy var thermometer = Thermometer()

    func sample(_ items: Set<String>) -> SystemSnapshot {
        var s = SystemSnapshot()
        s.thermalState = ProcessInfo.processInfo.thermalState.rawValue
        if items.contains("cpu") { s.cpu = cpuUsage() }
        if items.contains("ram") {
            s.ramTotal = ProcessInfo.processInfo.physicalMemory
            s.ramUsed = memoryUsed()
        }
        if items.contains("temp") { s.temperature = thermometer.cpuTemperature() }
        if items.contains("battery") { (s.battery, s.charging) = Self.battery() }
        if items.contains("net") { (s.netIn, s.netOut) = networkRates() }
        if items.contains("disk") {
            let attrs = try? FileManager.default.attributesOfFileSystem(forPath: "/")
            s.diskFree = (attrs?[.systemFreeSize] as? NSNumber)?.uint64Value
        }
        if items.contains("load") {
            var l = [Double](repeating: 0, count: 3)
            if getloadavg(&l, 3) > 0 { s.load = l[0] }
        }
        return s
    }

    // MARK: CPU

    private func cpuUsage() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        let user = UInt64(t.0), system = UInt64(t.1), idle = UInt64(t.2), nice = UInt64(t.3)
        let busy = user + system + nice, total = busy + idle
        defer { lastCPU = (busy, total) }
        guard let last = lastCPU, total > last.total else { return nil }
        return Double(busy - last.busy) / Double(total - last.total) * 100
    }

    // MARK: Memoria

    /// Come "Memoria utilizzata" in Monitoraggio Attività: app + wired + compressa.
    private func memoryUsed() -> UInt64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        let page = UInt64(vm_kernel_page_size)
        let app = UInt64(stats.internal_page_count) - UInt64(stats.purgeable_count)
        return (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
    }

    // MARK: Batteria

    static func battery() -> (Int?, Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (nil, false) }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            let charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
            return (Int((Double(cur) / Double(max) * 100).rounded()), charging)
        }
        return (nil, false)
    }

    // MARK: Rete

    private func networkRates() -> (Double?, Double?) {
        var rx: UInt64 = 0, tx: UInt64 = 0
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return (nil, nil) }
        defer { freeifaddrs(addrs) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = p {
            let name = String(cString: ifa.pointee.ifa_name)
            if ifa.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), !name.hasPrefix("lo"),
               let data = ifa.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                rx += UInt64(data.pointee.ifi_ibytes)
                tx += UInt64(data.pointee.ifi_obytes)
            }
            p = ifa.pointee.ifa_next
        }
        let now = Date()
        defer { lastNet = (rx, tx, now) }
        guard let last = lastNet, rx >= last.rx, tx >= last.tx else { return (nil, nil) }
        let dt = max(0.1, now.timeIntervalSince(last.at))
        return (Double(rx - last.rx) / dt, Double(tx - last.tx) / dt)
    }

    // MARK: Formattazione (statica, per i test)

    static func percent(_ v: Double) -> String { "\(Int(v.rounded()))%" }

    /// "512 MB", "9.1 GB" (unità binarie, come Monitoraggio Attività).
    static func bytes(_ b: UInt64) -> String {
        let gb = Double(b) / 1_073_741_824
        if gb >= 100 { return "\(Int(gb.rounded())) GB" }
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return "\(Int((Double(b) / 1_048_576).rounded())) MB"
    }

    /// "0 KB/s", "340 KB/s", "1.2 MB/s".
    static func rate(_ bps: Double) -> String {
        let kb = bps / 1024
        if kb < 1000 { return "\(Int(kb.rounded())) KB/s" }
        return String(format: "%.1f MB/s", kb / 1024)
    }

    static func temperature(_ c: Double) -> String { "\(Int(c.rounded()))°" }

    static let thermalNames = ["normale", "medio", "alto", "critico"]
}

/// Temperatura della CPU dai sensori HID di Apple Silicon (le stesse letture usate da
/// app come Stats). Sono funzioni di IOKit non documentate: si cercano a runtime e, se
/// mancano o non rispondono, la temperatura resta semplicemente non disponibile.
final class Thermometer {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?

    /// Il client va tenuto in vita: i servizi che restituisce dipendono da lui.
    private let client: CFTypeRef?
    private let services: [(CFTypeRef, String)]
    private let copyEvent: CopyEventFn?
    private let getFloat: GetFloatFn?

    private static let temperatureEvent: Int64 = 15            // kIOHIDEventTypeTemperature
    private static let temperatureField: Int32 = 15 << 16       // IOHIDEventFieldBase(temperature)

    init() {
        let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
        func fn<T>(_ name: String, _: T.Type) -> T? {
            guard let h, let sym = dlsym(h, name) else { return nil }
            return unsafeBitCast(sym, to: T.self)
        }
        copyEvent = fn("IOHIDServiceClientCopyEvent", CopyEventFn.self)
        getFloat = fn("IOHIDEventGetFloatValue", GetFloatFn.self)
        guard let create = fn("IOHIDEventSystemClientCreate", CreateFn.self),
              let setMatching = fn("IOHIDEventSystemClientSetMatching", SetMatchingFn.self),
              let copyServices = fn("IOHIDEventSystemClientCopyServices", CopyServicesFn.self),
              let copyProperty = fn("IOHIDServiceClientCopyProperty", CopyPropertyFn.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else {
            self.client = nil
            services = []
            return
        }
        self.client = client
        // Sensori di temperatura: pagina 0xff00, uso 5.
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let all = (copyServices(client)?.takeRetainedValue() as? [CFTypeRef]) ?? []
        services = all.compactMap { s in
            let name = copyProperty(s, "Product" as CFString)?.takeRetainedValue() as? String ?? ""
            return (s, name)
        }
    }

    /// Media dei sensori dei core ("tdie" sui chip M1 e successivi; altrimenti dei sensori
    /// "Temp"/"tcal" della CPU). nil se nessun sensore risponde con un valore sensato.
    func cpuTemperature() -> Double? {
        guard let copyEvent, let getFloat, !services.isEmpty else { return nil }
        func read(_ filter: (String) -> Bool) -> [Double] {
            services.filter { filter($0.1) }.compactMap { s, _ in
                guard let ev = copyEvent(s, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
                let v = getFloat(ev, Self.temperatureField)
                return v > 5 && v < 130 ? v : nil
            }
        }
        var values = read { $0.lowercased().contains("tdie") }
        if values.isEmpty { values = read { $0.contains("pACC") || $0.contains("eACC") || $0.lowercased().contains("cpu") } }
        if values.isEmpty { values = read { _ in true } }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }
}
