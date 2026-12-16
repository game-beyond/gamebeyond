import Darwin

/// The program file each of the user's own processes runs, as the kernel
/// knows it: resolved, and true for a Windows process too, whose arguments
/// and environment Wine overwrites.
public enum ProcessPrograms {
    public struct Program {
        public let pid: pid_t
        public let path: [UInt8]
    }

    public static func all() -> [Program] {
        let me = getuid()
        var capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        var count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
        while count >= capacity {
            capacity *= 2
            pids = [pid_t](repeating: 0, count: capacity)
            count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
        }
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))  // PROC_PIDPATHINFO_MAXSIZE
        return pids.prefix(max(count, 0)).compactMap { pid in
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard pid > 0, proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size,
                  info.pbsi_uid == me else { return nil }
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            guard length > 0 else { return nil }
            return Program(pid: pid, path: Array(path.prefix(Int(length))))
        }
    }

    /// As `lsof -Fpn` prints them, a newline in a path escaped as `\n`.
    public static func lsofFields(_ programs: [Program]) -> [UInt8] {
        programs.reduce(into: [UInt8]()) { out, program in
            out += Array("p\(program.pid)\nn".utf8)
            for byte in program.path {
                if byte == UInt8(ascii: "\n") { out += Array("\\n".utf8) } else { out.append(byte) }
            }
            out.append(UInt8(ascii: "\n"))
        }
    }
}
