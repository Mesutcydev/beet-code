import Darwin
import Foundation

/// Remembers when the last output arrived, so a local generation can tell the
/// user it is still working instead of looking frozen.
final class StallClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()

    func touch() {
        lock.lock()
        last = Date()
        lock.unlock()
    }

    var idle: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return Date().timeIntervalSince(last)
    }
}

/// Memory the Mac can hand out without paging. Local models that stream their
/// weights from disk slow down sharply when this runs out.
enum SystemMemory {
    /// Free plus inactive pages, in GB. Nil when the kernel does not report it.
    static func availableGB() -> Double? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let pages = Double(stats.free_count) + Double(stats.inactive_count)
        return pages * Double(getpagesize()) / 1_073_741_824
    }
}
