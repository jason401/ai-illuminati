import Foundation
import Darwin
// Connects to a modelhub.sock, sends hello, prints the first reply line.
let path = CommandLine.arguments[1]
let fd = socket(AF_UNIX, SOCK_STREAM, 0)
var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
let b = Array(path.utf8); withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: b); $0[b.count] = 0 }
let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
guard rc == 0 else { print("connect failed"); exit(1) }
let hello = "{\"id\":\"h\",\"op\":\"hello\",\"params\":{\"protocol\":1,\"appName\":\"Probe\"}}\n"
_ = hello.withCString { write(fd, $0, strlen($0)) }
var out = Data(); var c: UInt8 = 0
while read(fd, &c, 1) == 1 { if c == 10 { break }; out.append(c) }
print("REPLY", String(decoding: out, as: UTF8.self))
