import DualisKit
import Foundation
import RPC
import VFSCore

/// The plugin's side of the protocol, for plugins written in Swift: hand it a `FileProvider` and it serves that
/// provider on standard input and output until the host goes away.
public enum PluginServer {
    public struct Setup: Sendable {
        public var user: String
        public var path: String
        public var secret: String?
    }

    private actor Holder {
        var provider: (any FileProvider)?
        func set(_ p: any FileProvider) { provider = p }
        func get() throws -> any FileProvider {
            guard let provider else { throw RPCError(code: -32002, message: "initialize was not called") }
            return provider
        }
    }

    public static func run(_ make: @escaping @Sendable (Setup) async throws -> any FileProvider) -> Never {
        let holder = Holder()
        Descriptor.makeBinary(Descriptor.standardInput)
        Descriptor.makeBinary(Descriptor.standardOutput)
        let peer = RPCPeer(input: Descriptor.standardInput, output: Descriptor.standardOutput, closeDescriptors: false) { method, params, _ in
            func path(_ key: String = "path") throws -> String {
                guard let p = params[key].string else { throw RPCError.invalidParams("missing \"\(key)\"") }
                return p
            }
            if method == "initialize" {
                await holder.set(try await make(Setup(user: params["user"].string ?? "", path: params["path"].string ?? "/", secret: params["secret"].string)))
                return ["protocol": 1]
            }
            let provider = try await holder.get()
            switch method {
            case "list": return ["entries": try JSONValue(encoding: try await provider.listAll(try path()).map(WireEntry.init))]
            case "stat": return try JSONValue(encoding: WireEntry(try await provider.stat(try path())))
            case "mkdir": try await provider.mkdir(try path())
            case "remove": try await provider.remove(try path())
            case "rename": try await provider.rename(try path("from"), to: try path("to"))
            case "read":
                let data = try await provider.read(try path(), offset: Int64(params["offset"].int ?? 0), length: params["length"].int ?? 0)
                return ["base64": .string(data.base64EncodedString())]
            case "write":
                guard let data = params["base64"].string.flatMap({ Data(base64Encoded: $0) }) else { throw RPCError.invalidParams("missing \"base64\"") }
                try await provider.write(try path(), offset: Int64(params["offset"].int ?? 0), data: data)
            case "finishWrite": try await provider.finishWrite(try path(), commit: params["commit"].bool ?? true)
            case "setModified": try await provider.setModified(try path(), to: params["time"].double ?? 0)
            default: throw RPCError.methodNotFound(method)
            }
            return true
        }
        // End of input means the host has closed the volume or quit; the plugin must not outlive it.
        peer.setCloseHandler { exit(0) }
        peer.start()
        dispatchMain()
    }
}
