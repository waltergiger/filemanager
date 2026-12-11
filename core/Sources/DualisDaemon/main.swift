import Foundation
import ServiceAPI

// The core without any window: a front end starts it and speaks JSON-RPC over its standard input and output.
var home = ProcessInfo.processInfo.environment["DUALIS_HOME"].map { URL(fileURLWithPath: $0) } ?? StdioHost.defaultSupportDir
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let a = arguments.removeFirst()
    if a == "--home", !arguments.isEmpty {
        home = URL(fileURLWithPath: arguments.removeFirst())
    } else {
        FileHandle.standardError.write(Data("usage: dualisd [--home <dir>]\n".utf8))
        exit(2)
    }
}
let supportDir = home
Task { await StdioHost.run(supportDir: supportDir) }
dispatchMain()
