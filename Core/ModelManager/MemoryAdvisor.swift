import Darwin
import Foundation

/// A GGUF whose per-layer embedding (PLE / "Engram") table is paged from
/// SSD on demand (llama.cpp `--lazy-mode on` + mmap). The weights
/// deliberately exceed RAM: only the non-PLE tensors stay resident, so
/// admission projects the RESIDENT bytes against a dedicated budget
/// instead of the whole file against the normal one. Top-level and public —
/// the `LLMEngine` protocol's SSD-aware load takes one, and a public
/// requirement cannot name an internal type.
public struct SSDBacking: Sendable, Equatable {
    /// On-disk bytes minus the SSD-paged table (i.e. what stays resident).
    public let residentBytes: Int64
    /// Byte size of the paged table, for logs and UI copy.
    public let pagedBytes: Int64

    public init(residentBytes: Int64, pagedBytes: Int64) {
        self.residentBytes = residentBytes
        self.pagedBytes = pagedBytes
    }
}

/// The single authority for model-load admission decisions.
///
/// Nothing else in the app decides whether a model may load — engines ask
/// `MemoryAdvisor` and obey. Measurement uses `phys_footprint` (not
/// `resident_size`, which double-counts Metal/GPU buffers on Apple Silicon).
///
/// Formulas adapted from the ios-local-llm project (MIT):
/// - available budget = physical RAM × (1 − osReserveFraction)  → 80% usable
/// - projected footprint = on-disk weights × workingSetOverhead + headroomReserve
/// - verdict: fits < 60% of budget, marginal < 95%, otherwise won't fit
enum MemoryAdvisor {

    struct Budget: Sendable, Equatable {
        let physicalTotal: UInt64
        let usableBudget: UInt64
        let currentFootprint: UInt64
        let projectedFootprint: UInt64
        let verdict: Verdict
    }

    enum Verdict: Sendable, Equatable {
        case fits
        case marginal
        case wontFit(String)

        var fitsLoad: Bool {
            switch self {
            case .fits, .marginal: true
            case .wontFit: false
            }
        }
    }

    enum AdmissionError: Error, LocalizedError, Equatable {
        case thermalCritical
        case pressureCooldown
        case wontFit(String)

        var errorDescription: String? {
            switch self {
            case .thermalCritical:
                return "The Mac is critically hot. Model loading is blocked until it cools down."
            case .pressureCooldown:
                return "Memory pressure just forced an emergency unload. Waiting out the cooldown before loading again."
            case .wontFit(let reason):
                return reason
            }
        }
    }

    // MARK: Tunables (kept internal so they can be adjusted after real-world testing)

    /// Fraction of physical RAM reserved for the OS and other apps.
    ///
    /// A local model shares unified memory with macOS, Metal, the app, and
    /// any model helper processes. Keeping 30% outside the model budget avoids
    /// admitting a checkpoint that fits only on paper and then stalls during
    /// its first prefill on a 16 GB Mac.
    nonisolated(unsafe) static var osReserveFraction: Double = 0.30
    /// On-disk weights → peak working-set multiplier for in-process MLX
    /// checkpoints (page-in spike + allocator slack).
    nonisolated(unsafe) static var workingSetOverhead: Double = 1.3
    /// Fixed headroom kept free above the projected working set.
    nonisolated(unsafe) static var headroomReserveBytes: UInt64 = 500_000_000
    /// GGUF weights are memory-mapped by the llama.cpp helper. Counting the
    /// whole file once plus a small launch cushion is a better upper bound
    /// than applying MLX's allocator multiplier a second time. KV cache
    /// memory is fitted separately by `GGUFEngine.Planner`.
    static let ggufWorkingSetOverhead: Double = 1.0
    static let ggufHeadroomReserveBytes: UInt64 = 350_000_000
    /// Headroom below which a critical memory-pressure event dumps the resident model.
    nonisolated(unsafe) static var criticalDumpHeadroom: UInt64 = 700_000_000
    /// Loads are blocked for this long after an emergency dump (avoids racing the kernel's reclaim).
    nonisolated(unsafe) static var pressureCooldownSeconds: TimeInterval = 20

    private static let cooldownLock = NSLock()
    nonisolated(unsafe) private static var pressureLoadBlockedUntil: Date = .distantPast

    // MARK: Measurements

    /// Total physical RAM.
    static var physicalMemory: UInt64 {
        UInt64(ProcessInfo.processInfo.physicalMemory)
    }

    /// Total model budget on a clean process. EnginePool uses this for a
    /// conservative resident-set reservation so lazy MLX mappings and GGUF
    /// helper processes cannot both look free before their pages are touched.
    static var cleanUsableBudget: UInt64 {
        UInt64(Double(physicalMemory) * (1.0 - osReserveFraction))
    }

    /// This process's true memory footprint. `phys_footprint` matches what the
    /// kernel charges us and includes Metal buffers; `resident_size` would
    /// over-report once the GPU touches weights.
    static var processFootprint: UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { infoPointer in
            infoPointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return UInt64(info.phys_footprint)
    }

    /// True physical footprint for a child process. `resident_size` misses
    /// some unified-memory accounting; rusage v4 exposes the same
    /// `phys_footprint` concept used for Beet Code's own task.
    static func processFootprint(pid: Int32) -> UInt64? {
        guard pid > 0 else { return nil }
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            // C declares this as `rusage_info_t *` where rusage_info_t is
            // `void *`, but the function writes the struct directly into the
            // supplied storage. Match the canonical `(rusage_info_t *)&info`
            // cast without introducing an intermediate pointer variable.
            let buffer = UnsafeMutableRawPointer(pointer)
                .assumingMemoryBound(to: rusage_info_t?.self)
            return proc_pid_rusage(pid, RUSAGE_INFO_V4, buffer)
        }
        guard result == 0 else { return nil }
        return info.ri_phys_footprint
    }

    // NOTE: `os_proc_available_memory()` is iOS-only. On macOS the budget is
    // derived from physical RAM and our own footprint, with kernel pressure
    // arriving out-of-band via MemoryPressureCoordinator.

    /// RAM usable for models after the OS reserve, minus what we already use.
    static var availableBudget: UInt64 {
        usableBudgetMinusCurrentFootprint(physical: physicalMemory, footprint: processFootprint)
    }

    // MARK: SSD-backed (PLE) models

    /// Fraction of physical RAM held back for the OS on the SSD-backed path.
    /// File-backed mmap pages are kernel-reclaimable (a page-out re-reads from
    /// SSD), so the normal 30% reserve is not required — but macOS, the app
    /// and GPU still need room, hence a smaller, explicit reserve.
    nonisolated(unsafe) static var osReserveFractionSsdBacked: Double = 0.09

    /// Sniffs a GGUF model directory for a PLE table. Cheap (32 MB header
    /// read) and cached per directory+size so card UI and admission share it.
    static func ssdBacking(forModelAt directory: URL) -> SSDBacking? {
        let ggufCandidates = (try? FileManager.default.contentsOfDirectory(
            atPath: directory.path)) ?? []
        guard let ggufName = ggufCandidates.first(where: { $0.hasSuffix(".gguf") }),
              let attrs = try? FileManager.default.attributesOfItem(
                atPath: directory.appendingPathComponent(ggufName).path),
              let fileBytes = (attrs[.size] as? NSNumber)?.int64Value
        else { return nil }
        let key = "\(directory.path)#\(fileBytes)"
        ssdBackingCacheLock.lock()
        if ssdBackingCache.keys.contains(key) {
            let cached = ssdBackingCache[key]
            ssdBackingCacheLock.unlock()
            return cached ?? nil
        }
        ssdBackingCacheLock.unlock()

        let metadata = GGUFMetadata.read(from: directory.appendingPathComponent(ggufName))
        var backing: SSDBacking?
        if let metadata, metadata.isPleCapable, let pleBytes = metadata.pleTableBytes,
           fileBytes > pleBytes {
            backing = SSDBacking(
                residentBytes: fileBytes - pleBytes,
                pagedBytes: pleBytes)
        }
        ssdBackingCacheLock.lock()
        ssdBackingCache[key] = backing
        ssdBackingCacheLock.unlock()
        return backing
    }

    private static let ssdBackingCacheLock = NSLock()
    private nonisolated(unsafe) static var ssdBackingCache: [String: SSDBacking?] = [:]

    /// Budget basis for an SSD-backed load: physical × (1 − ssdReserve) minus
    /// this process's footprint.
    static var cleanUsableBudgetSsdBacked: UInt64 {
        usableBudgetSsdBacked(footprint: 0)
    }

    /// Budget basis for an SSD-backed load: physical × (1 − ssdReserve) minus
    /// this process's footprint.
    static func usableBudgetSsdBacked(footprint: UInt64? = nil) -> UInt64 {
        let usableTotal = Double(physicalMemory) * (1.0 - osReserveFractionSsdBacked)
        let used = footprint ?? processFootprint
        let usable = UInt64(usableTotal)
        return used >= usable ? 0 : usable - used
    }

    /// SSD-backed verdict: the whole point is that the projection exceeds the
    /// normal budget, so the 60/95% bands do not apply — admitted iff the
    /// projected RESIDENT peak fits the dedicated budget at all.
    static func verdictSsdBacked(projected: UInt64, budget: UInt64) -> Verdict {
        guard budget > 0 else { return .wontFit("No memory budget available to evaluate.") }
        return projected <= budget
            ? .marginal  // deliberately "marginal": file-backed paging is expected
            : .wontFit("Projected resident peak \(ByteFormatter.bytes(projected)) exceeds the SSD-backed budget \(ByteFormatter.bytes(budget)).")
    }

    // MARK: Verdicts

    /// Projected peak footprint for a model with the given on-disk byte size.
    static func projectedFootprint(
        diskBytes: Int64,
        format: CatalogModel.Format = .mlx,
        ssdBacking: SSDBacking? = nil
    ) -> UInt64 {
        guard diskBytes > 0 else { return 0 }
        if let ssdBacking, format == .gguf {
            let resident = max(ssdBacking.residentBytes, 0)
            let projected = Double(resident) + Double(ggufHeadroomReserveBytes)
            return UInt64(min(projected, Double(UInt64.max / 2)))
        }
        let overhead: Double
        let headroom: UInt64
        switch format {
        case .qwenStreaming:
            return QwenStreamBudget.resolve(availableBytes: UInt64.max / 2)!.reservedBytes
        case .gguf:
            overhead = ggufWorkingSetOverhead
            headroom = ggufHeadroomReserveBytes
        case .mlx, .coreAI:
            overhead = workingSetOverhead
            headroom = headroomReserveBytes
        }
        let projected = Double(diskBytes) * overhead + Double(headroom)
        return UInt64(min(projected, Double(UInt64.max / 2)))
    }

    static func budget(
        diskBytes: Int64,
        format: CatalogModel.Format = .mlx,
        ssdBacking: SSDBacking? = nil
    ) -> Budget {
        let physical = physicalMemory
        let footprint = processFootprint
        if let ssdBacking, format == .gguf {
            let usable = usableBudgetSsdBacked(footprint: footprint)
            let projected = projectedFootprint(diskBytes: diskBytes, format: format, ssdBacking: ssdBacking)
            return Budget(
                physicalTotal: physical,
                usableBudget: usable,
                currentFootprint: footprint,
                projectedFootprint: projected,
                verdict: verdictSsdBacked(projected: projected, budget: usable))
        }
        let usable = usableBudgetMinusCurrentFootprint(physical: physical, footprint: footprint)
        let projected = format == .qwenStreaming
            ? (QwenStreamBudget.resolve(availableBytes: UInt64(Double(usable) * 0.95))?.reservedBytes
                ?? projectedFootprint(diskBytes: diskBytes, format: format))
            : projectedFootprint(diskBytes: diskBytes, format: format)
        return Budget(
            physicalTotal: physical,
            usableBudget: usable,
            currentFootprint: footprint,
            projectedFootprint: projected,
            verdict: verdict(projected: projected, budget: usable)
        )
    }

    /// Verdict for a model on a clean machine, before accounting for a model
    /// that may already be resident. This lets the UI reject an oversized
    /// replacement before unloading the model that is currently working.
    static func freshLoadVerdict(
        diskBytes: Int64,
        format: CatalogModel.Format = .mlx,
        ssdBacking: SSDBacking? = nil
    ) -> Verdict {
        let physical = physicalMemory
        if let ssdBacking, format == .gguf {
            let usable = UInt64(Double(physical) * (1.0 - osReserveFractionSsdBacked))
            let projected = projectedFootprint(diskBytes: diskBytes, format: format, ssdBacking: ssdBacking)
            return verdictSsdBacked(projected: projected, budget: usable)
        }
        let usable = UInt64(Double(physical) * (1.0 - osReserveFraction))
        return verdict(
            projected: projectedFootprint(diskBytes: diskBytes, format: format),
            budget: usable)
    }

    static func verdict(projected: UInt64, budget: UInt64) -> Verdict {
        guard budget > 0 else { return .wontFit("No memory budget available to evaluate.") }
        let ratio = Double(projected) / Double(budget)
        if ratio <= 0.60 { return .fits }
        if ratio <= 0.95 { return .marginal }
        return .wontFit(
            "Projected peak \(ByteFormatter.bytes(projected)) exceeds the safe memory budget "
                + "\(ByteFormatter.bytes(budget)) (needs ≤ 95%). Try a smaller quantization.")
    }

    // MARK: Admission gate

    /// The one gate every model load must pass. Thermal critical and the
    /// post-pressure cooldown are safety stops that cannot be bypassed.
    static func admitLoad(
        diskBytes: Int64,
        format: CatalogModel.Format = .mlx,
        ssdBacking: SSDBacking? = nil,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws {
        try checkTransientLoadGuards(thermalState: thermalState)
        let verdict = budget(diskBytes: diskBytes, format: format, ssdBacking: ssdBacking).verdict
        if case .wontFit(let reason) = verdict {
            throw AdmissionError.wontFit(reason)
        }
    }

    /// Admission for a replacement model before any existing resident is
    /// unloaded. It prevents a model that cannot fit on a clean machine from
    /// taking the currently usable model down with it.
    static func admitFreshLoad(
        diskBytes: Int64,
        format: CatalogModel.Format = .mlx,
        ssdBacking: SSDBacking? = nil,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws {
        try checkTransientLoadGuards(thermalState: thermalState)
        if case .wontFit(let reason) = freshLoadVerdict(
            diskBytes: diskBytes, format: format, ssdBacking: ssdBacking) {
            throw AdmissionError.wontFit(reason)
        }
    }

    /// Records that an emergency dump happened; starts the load cooldown.
    static func notePressureDump() {
        cooldownLock.lock()
        pressureLoadBlockedUntil = Date().addingTimeInterval(pressureCooldownSeconds)
        cooldownLock.unlock()
        Log.memory.warning("Emergency model dump performed; loads blocked for \(self.pressureCooldownSeconds)s")
    }

    /// True when our own headroom is low enough that critical pressure is our problem.
    static var shouldDumpOnCriticalPressure: Bool {
        availableBudget < criticalDumpHeadroom
    }

    private static func checkTransientLoadGuards(thermalState: ProcessInfo.ThermalState) throws {
        if thermalState == .critical {
            throw AdmissionError.thermalCritical
        }
        cooldownLock.lock()
        let blockedUntil = pressureLoadBlockedUntil
        cooldownLock.unlock()
        if Date() < blockedUntil {
            throw AdmissionError.pressureCooldown
        }
    }

    private static func usableBudgetMinusCurrentFootprint(physical: UInt64, footprint: UInt64) -> UInt64 {
        let usableTotal = Double(physical) * (1.0 - osReserveFraction)
        let usable = UInt64(usableTotal)
        return footprint >= usable ? 0 : usable - footprint
    }
}
