// The bridge a model's tool starts: `HarnessTools <socket> <session> <browser|terminal>`.
// It speaks MCP over stdin/stdout and passes every line to Harness over a local socket, which only
// this Mac's user can open. Harness answers; this passes the answers back.
import Foundation

let args = CommandLine.arguments
guard args.count >= 4 else { FileHandle.standardError.write("usage: HarnessTools <socket> <session> <browser|terminal>\n".data(using: .utf8)!); exit(2) }

let fd = socket(AF_UNIX, SOCK_STREAM, 0)
var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
withUnsafeMutableBytes(of: &addr.sun_path) { raw in
    let bytes = Array(args[1].utf8.prefix(raw.count - 1))
    raw.copyBytes(from: bytes + [0])
}
let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
guard ok == 0 else { FileHandle.standardError.write("Meldryn isn't running.\n".data(using: .utf8)!); exit(1) }

func send(_ s: String) {
    var data = Array(s.utf8); data.append(0x0A)
    var off = 0
    while off < data.count { let n = data[off...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }; if n <= 0 { exit(0) }; off += n }
}
send(#"{"harness":"hello","session":"\#(args[2])","kind":"\#(args[3])"}"#)

// Harness → model
Thread.detachNewThread {
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(fd, &buf, buf.count)
        if n <= 0 { exit(0) }
        FileHandle.standardOutput.write(Data(buf[0..<n]))
    }
}
// model → Harness
while let line = readLine(strippingNewline: true) { if !line.isEmpty { send(line) } }
exit(0)
