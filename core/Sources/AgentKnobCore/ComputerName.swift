import Foundation

#if canImport(SystemConfiguration)
    import SystemConfiguration
#endif

public enum ComputerName {
    /// The name the computer goes by on the local network (`<name>.local`). On macOS the system one
    /// can be different, assigned by the network it is connected to: the Bonjour one is what counts.
    public static var local: String {
        #if canImport(SystemConfiguration)
            if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty { return name }
        #endif
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count - 1) == 0 else { return "" }
        let name = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        return name.hasSuffix(".local") ? String(name.dropLast(6)) : name
    }
}
