import AppKit
import IOKit
import Metal

/// Estos tres widgets Mini de Stats muestran el porcentaje de uso del recurso.
enum StatsMetric: String, CaseIterable {
    case cpu = "CPU", gpu = "GPU", ram = "RAM"

    static let bundleID = "eu.exelban.Stats"
    var itemKey: String { "\(Self.bundleID)|\(rawValue): Mini" }

    @MainActor func image(percent: Int) -> NSImage {
        let text = "\(percent)%" as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let size = text.size(withAttributes: attributes)
        let image = NSImage(size: NSSize(width: ceil(size.width), height: ceil(size.height)), flipped: false) { _ in
            text.draw(at: .zero, withAttributes: attributes)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "\(rawValue) \(percent) %, medido por Repisa"
        return image
    }
}

/// Mediciones del sistema para las fichas que macOS ha dejado de dibujar en la barra.
actor StatsUsage {
    private var previousCPU: [UInt32]?

    func sample(_ metrics: [StatsMetric]) -> [StatsMetric: Int] {
        var result: [StatsMetric: Int] = [:]
        if !metrics.contains(.cpu) { previousCPU = nil }
        for metric in metrics {
            let percent: Double?
            switch metric {
            case .cpu: percent = cpuPercent()
            case .ram: percent = ramPercent()
            case .gpu: percent = gpuPercent()
            }
            if let percent, (0...100).contains(percent) { result[metric] = Int(percent.rounded()) }
        }
        return result
    }

    private func cpuPercent() -> Double? {
        var load = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: load) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &load) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { previousCPU = nil; return nil }
        let (user, system, idle, nice) = load.cpu_ticks
        let ticks = [user, system, idle, nice]
        defer { previousCPU = ticks }
        guard let previousCPU else { return nil }
        let delta = zip(ticks, previousCPU).map { Double($0 &- $1) }
        let total = delta.reduce(0, +)
        return total > 0 ? 100 * (total - delta[2]) / total : nil
    }

    private func ramPercent() -> Double? {
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let resident = Double(vm.active_count) + Double(vm.inactive_count) + Double(vm.speculative_count)
        let used = resident + Double(vm.wire_count) + Double(vm.compressor_page_count)
            - Double(vm.purgeable_count) - Double(vm.external_page_count)
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        return total > 0 ? 100 * used * Double(vm_page_size) / total : nil
    }

    private func gpuPercent() -> Double? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(device.registryID))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        let property = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)
        let counters = property?.takeRetainedValue() as? [String: Any]
        return (counters?["Device Utilization %"] as? NSNumber)?.doubleValue
    }
}
