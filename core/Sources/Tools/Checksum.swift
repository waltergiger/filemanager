#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import DualisKit
import Foundation
import VFSCore

public enum ChecksumAlgorithm: String, Sendable, CaseIterable {
    case sha256 = "SHA-256", sha1 = "SHA-1", md5 = "MD5"
}

public enum Checksum {
    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// MD5 and SHA-1 are offered because published checksums still use them; they prove a download is intact, not
    /// that it is authentic. Only SHA-256 resists deliberate tampering.
    public static func compute(_ path: String, provider: any FileProvider, algorithm: ChecksumAlgorithm,
                               onBytes: @Sendable (Int64) -> Void = { _ in }) async throws -> String {
        var sha256 = SHA256(), sha1 = Insecure.SHA1(), md5 = Insecure.MD5()
        let chunk = 1 << 20
        var offset: Int64 = 0
        while true {
            try Task.checkCancellation()
            let data = try await provider.read(path, offset: offset, length: chunk)
            switch algorithm {
            case .sha256: sha256.update(data: data)
            case .sha1: sha1.update(data: data)
            case .md5: md5.update(data: data)
            }
            offset += Int64(data.count)
            onBytes(offset)
            if data.count < chunk { break }
        }
        switch algorithm {
        case .sha256: return hex(sha256.finalize())
        case .sha1: return hex(sha1.finalize())
        case .md5: return hex(md5.finalize())
        }
    }
}

public enum ContentCompare {
    /// Offset of the first differing byte, or nil when both files are identical. A shorter file differs at its end.
    public static func firstDifference(_ a: String, on pa: any FileProvider, _ b: String, on pb: any FileProvider) async throws -> Int64? {
        let chunk = 1 << 20
        var offset: Int64 = 0
        while true {
            try Task.checkCancellation()
            let at = offset
            async let left = pa.read(a, offset: at, length: chunk)
            async let right = pb.read(b, offset: at, length: chunk)
            let (l, r) = try await (left, right)
            if l != r {
                let common = min(l.count, r.count)
                let first = zip(l, r).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? common
                return offset + Int64(first)
            }
            if l.count < chunk { return nil }
            offset += Int64(l.count)
        }
    }
}
