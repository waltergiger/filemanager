import Foundation

/// Serves the dispatcher to the program that started this process, over standard input and output.
/// Nothing else can reach it: only the parent holds the two pipes.
public enum StdioHost {
    public static func run(supportDir: URL) async -> Never {
        let service = InProcessService(supportDir: supportDir)
        let dispatcher = ServiceDispatcher(service: service)
        Descriptor.makeBinary(Descriptor.standardInput)
        Descriptor.makeBinary(Descriptor.standardOutput)
        let peer = RPCPeer(input: Descriptor.standardInput, output: Descriptor.standardOutput, closeDescriptors: false) { method, params, peer in
            try await dispatcher.handle(method, params) { peer.notify($0, $1) }
        }
        // End of input means the front end is gone; the core must not outlive it.
        peer.setCloseHandler {
            service.shutdown()
            exit(0)
        }
        peer.start()
        while true { try? await Task.sleep(for: .seconds(3600)) }
    }

    /// `%APPDATA%\Dualis` on Windows, `~/Library/Application Support/Dualis` on macOS.
    public static var defaultSupportDir: URL {
        #if os(Windows)
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["APPDATA"] ?? NSHomeDirectory()).appendingPathComponent("Dualis")
        #else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Dualis")
        #endif
    }
}
