import Foundation

// OWNER: Stage 7 Worker 3 (Connect engine). IDEAS §5 "Local model check".

extension MacCapability {
    /// Reads chip (sysctl machdep.cpu.brand_string), memory (ProcessInfo.physicalMemory) and free disk
    /// (volumeAvailableCapacityForImportantUsage of the home volume). Cheap; safe off the main thread.
    public static func current() -> MacCapability {
        MacCapability(chipName: chipBrandString(),
                      memoryGB: Int(ProcessInfo.processInfo.physicalMemory >> 30),
                      freeDiskGB: freeDiskGB())
    }

    static func chipBrandString() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return "" }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// 0 when the Mac doesn't say.
    static func freeDiskGB() -> Int {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let bytes = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage else { return 0 }
        return Int(bytes >> 30)
    }
}

extension LocalModelAdvice {
    /// The verdict for `mac`: <16 GB tooSlow, 16 small (4–8B), 24–32 good (9B; 27B works but slow), 64+ great.
    /// Between bands it rounds down (20 GB small, 48 GB good).
    public static func advise(for mac: MacCapability) -> LocalModelAdvice {
        let (tier, size, needed): (Tier, String, Int) = switch mac.memoryGB {
        case ..<16: (.tooSlow, "", 0)
        case 16..<24: (.small, "4–8B", 5)
        case 24..<64: (.good, "9B", 7)
        default: (.great, "27B", 17)
        }
        return LocalModelAdvice(tier: tier, suggestedSize: size, diskNeededGB: needed,
                                diskIsShort: needed > 0 && mac.freeDiskGB < needed)
    }
}
