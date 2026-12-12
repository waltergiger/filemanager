import Foundation
import ServiceAPI

// The core without any window: a front end starts it and speaks JSON-RPC over its standard input and output.
var home = ProcessInfo.processInfo.environment["DUALIS_HOME"].map { URL(fileURLWithPath: $0) } ?? StdioHost.defaultSupportDir
// It also listens where `dualisctl` looks for a running Dualis, unless told not to.
var socket = true
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let a = arguments.removeFirst()
    if a == "--home", !arguments.isEmpty {
        home = URL(fileURLWithPath: arguments.removeFirst())
    } else if a == "--no-socket" {
        socket = false
    } else {
        FileHandle.standardError.write(Data("usage: dualisd [--home <dir>] [--no-socket]\n".utf8))
        exit(2)
    }
}
let supportDir = home
let listen = socket
Task { await StdioHost.run(supportDir: supportDir, socket: listen) }
dispatchMain()
