#if os(Windows)
import Foundation
import RPC
import WinSDK

/// The Windows form of "owned by the user and not replaceable by other accounts": the owner and every rule of the
/// access list are read, and anyone besides the user, SYSTEM and the Administrators group who may write, delete
/// or re-permission the item makes it unsafe. Those two are accepted because they can do anything on the machine
/// anyway. Whatever cannot be read or understood counts as unsafe, so a plugin is refused rather than started.
enum WindowsAccess {
    // Rights that let an account change or replace the item: write data, append, write extended attributes,
    // delete a child, write attributes, DELETE, WRITE_DAC, WRITE_OWNER, GENERIC_ALL, GENERIC_WRITE.
    private static let changing: DWORD = 0x2 | 0x4 | 0x10 | 0x40 | 0x100 | 0x1_0000 | 0x4_0000 | 0x8_0000 | 0x1000_0000 | 0x4000_0000
    private static let allowed: BYTE = 0, denied: BYTE = 1, inheritOnly: BYTE = 0x8

    static func problem(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard var me = WindowsIdentity.currentUser() else { return "The current user could not be determined" }
        var owner: PSID?
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        let native = path.replacingOccurrences(of: "/", with: "\\")
        let status = native.withCString(encodedAs: UTF16.self) {
            // 1 | 4: owner and access list.
            GetNamedSecurityInfoW($0, SE_FILE_OBJECT, 1 | 4, &owner, nil, &list, nil, &descriptor)
        }
        guard status == 0, let owner else { return "The program is missing" }
        defer { LocalFree(descriptor) }
        guard trusted(owner, &me) else { return "\(name) belongs to another user" }
        // No access list at all means everyone may do everything.
        guard let list else { return "\(name) can be changed by other users" }
        var size = ACL_SIZE_INFORMATION()
        guard GetAclInformation(list, &size, DWORD(MemoryLayout<ACL_SIZE_INFORMATION>.size), AclSizeInformation) else {
            return "The access rules of \(name) cannot be read"
        }
        for index in 0..<size.AceCount {
            var raw: LPVOID?
            guard GetAce(list, index, &raw), let raw else { return "The access rules of \(name) cannot be read" }
            let header = raw.assumingMemoryBound(to: ACE_HEADER.self).pointee
            if header.AceType == denied || header.AceFlags & inheritOnly != 0 { continue }
            guard header.AceType == allowed else { return "\(name) has access rules of a kind that is not understood" }
            let mask = raw.assumingMemoryBound(to: ACCESS_ALLOWED_ACE.self).pointee.Mask
            let sid = raw + MemoryLayout<ACCESS_ALLOWED_ACE>.offset(of: \.SidStart)!
            if mask & changing != 0 && !trusted(sid, &me) { return "\(name) can be changed by other users" }
        }
        return nil
    }

    /// The folder the Swift runtime of this process was loaded from.
    static func runtimeFolder() -> String? {
        guard let module = "swiftCore.dll".withCString(encodedAs: UTF16.self, { GetModuleHandleW($0) }) else { return nil }
        var buffer = [WCHAR](repeating: 0, count: 1024)
        let length = GetModuleFileNameW(module, &buffer, DWORD(buffer.count))
        guard length > 0, length < DWORD(buffer.count) else { return nil }
        return (String(decoding: buffer.prefix(Int(length)), as: UTF16.self) as NSString).deletingLastPathComponent
    }

    private static func trusted(_ sid: PSID, _ me: inout [UInt8]) -> Bool {
        if IsWellKnownSid(sid, WinLocalSystemSid) || IsWellKnownSid(sid, WinBuiltinAdministratorsSid) { return true }
        return me.withUnsafeMutableBytes { EqualSid(sid, $0.baseAddress) }
    }
}
#endif
