import Foundation
import VFSCore

public struct RPCError: Error, Equatable, Sendable, Codable {
    public var code: Int
    public var message: String
    /// For file-system failures: the name of the error case, so the other side can rebuild the exact error.
    public var kind: String?

    public init(code: Int, message: String, kind: String? = nil) {
        self.code = code
        self.message = message
        self.kind = kind
    }

    public static let closed = RPCError(code: -32001, message: "Connection closed")
    public static func methodNotFound(_ name: String) -> RPCError { RPCError(code: -32601, message: "Unknown method \(name)") }
    public static func invalidParams(_ why: String) -> RPCError { RPCError(code: -32602, message: "Invalid parameters: \(why)") }
    static let parse = RPCError(code: -32700, message: "Not valid JSON")

    private static let names: [(String, VFSError)] = [
        ("notFound", .notFound), ("notDirectory", .notDirectory), ("permissionDenied", .permissionDenied), ("exists", .exists),
        ("unsupported", .unsupported), ("offline", .offline), ("timeout", .timeout), ("authFailed", .authFailed),
        ("hostKeyChanged", .hostKeyChanged), ("untrusted", .untrusted),
    ]

    public init(_ error: Error) {
        if let e = error as? RPCError { self = e; return }
        if error is CancellationError { self.init(code: -32800, message: "Cancelled", kind: "cancelled"); return }
        guard let e = error as? VFSError else { self.init(code: -32603, message: error.localizedDescription); return }
        switch e {
        case .io(let n): self.init(code: -32000, message: e.message, kind: "io:\(n)")
        case .unknownVolume(let v): self.init(code: -32000, message: e.message, kind: "unknownVolume:\(v)")
        default: self.init(code: -32000, message: e.message, kind: Self.names.first { $0.1 == e }?.0)
        }
    }

    /// The file-system error this stands for; anything unrecognised is a plain I/O error.
    public var vfs: VFSError {
        guard let kind else { return self == .closed ? .offline : .io(EIO) }
        if kind.hasPrefix("io:") { return .io(Int32(kind.dropFirst(3)) ?? EIO) }
        if kind.hasPrefix("unknownVolume:") { return .unknownVolume(String(kind.dropFirst(14))) }
        return Self.names.first { $0.0 == kind }?.1 ?? .io(EIO)
    }
}
