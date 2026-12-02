import Foundation
import Darwin

/// Reads 64-bit per-interface byte counters straight from the kernel routing socket
/// (`sysctl(CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0)` → `if_msghdr2.ifm_data: if_data64`).
/// No privileges are required. This is the same source `netstat -ib` uses.
public enum InterfaceReader {
    private static let rtmIfInfo2: UInt8 = 0x12 // RTM_IFINFO2

    public static func read() -> [InterfaceSnapshot] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return [] }
        // Interfaces can appear between the two calls; leave headroom.
        length += 4096
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return [] }

        var result: [InterfaceSnapshot] = []
        buffer.withUnsafeBytes { raw in
            var offset = 0
            let headerSize = MemoryLayout<if_msghdr>.size
            while offset + headerSize <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let messageLength = Int(header.ifm_msglen)
                guard messageLength > 0 else { break }
                if header.ifm_type == rtmIfInfo2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let msg = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let index = UInt32(msg.ifm_index)
                    var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(index, &nameBuffer) != nil {
                        let name = String(cString: nameBuffer)
                        let flags = Int32(msg.ifm_flags)
                        let up = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
                        result.append(InterfaceSnapshot(
                            name: name,
                            index: index,
                            rxBytes: msg.ifm_data.ifi_ibytes,
                            txBytes: msg.ifm_data.ifi_obytes,
                            isUp: up,
                            width: .bits64))
                    }
                }
                offset += messageLength
            }
        }
        return result
    }

    /// Kernel boot time (seconds since 1970). Used to know whether persisted counters are still valid.
    public static func bootTime() -> Int64 {
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return 0 }
        return Int64(tv.tv_sec)
    }
}
