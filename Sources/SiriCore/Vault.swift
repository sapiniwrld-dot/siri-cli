import CryptoKit
import Foundation

/// Encrypts saved chats and memories with AES-GCM, which also shows when a file
/// was damaged or changed. The key is made by this Mac's Secure Enclave. The key
/// file is useless on any other Mac, so a copied or stolen folder can not be read.
/// A program that already runs as this user can still ask the chip for the key.
public struct Vault: Sendable {
    /// Where keys come from. Tests use a stand-in.
    struct KeyMaker: Sendable {
        /// A new key in the form that is stored in the key file.
        var create: @Sendable () throws -> Data
        var unwrap: @Sendable (Data) throws -> SymmetricKey

        static let secureEnclave = KeyMaker(create: {
            guard SecureEnclave.isAvailable else { throw ToolError("This Mac has no Secure Enclave, so nothing can be saved encrypted.") }
            return try SecureEnclave.P256.KeyAgreement.PrivateKey().dataRepresentation
        }, unwrap: {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: $0)
            return try key.sharedSecretFromKeyAgreement(with: key.publicKey)
                .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("siri-cli saved files 1".utf8), outputByteCount: 32)
        })
    }

    static let mark = Data("SIRICLI1".utf8)
    private let key: SymmetricKey

    public init(folder: URL = appFolder) throws { try self.init(folder: folder, keys: .secureEnclave) }

    /// Opens the key, or makes one and encrypts the files saved before. Until that
    /// is done the key is called key.new, so an interrupted start goes on with it.
    /// Afterwards plain files are refused: someone else put them there.
    init(folder: URL, keys: KeyMaker) throws {
        let final = folder.appendingPathComponent("key"), new = folder.appendingPathComponent("key.new")
        let manager = FileManager.default
        func open(_ url: URL) throws -> SymmetricKey {
            do { return try keys.unwrap(Data(contentsOf: url)) } catch {
                throw ToolError("The key for your saved chats (\(url.path)) can not be opened on this Mac. Nothing was changed. Chats are not saved until you restore that file, or remove it to start over without the old chats.")
            }
        }
        if manager.fileExists(atPath: final.path) { key = try open(final); return }
        // Two starts at once must not make two keys: the files of one would be lost.
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = Darwin.open(folder.appendingPathComponent("key.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX) == 0 else { throw ToolError("Cannot make a key for your saved chats.") }
        defer { close(lock) }
        if manager.fileExists(atPath: final.path) { key = try open(final); return }
        if !manager.fileExists(atPath: new.path) { try writePrivately(keys.create(), to: new) }
        key = try open(new)
        let sessions = folder.appendingPathComponent("sessions")
        let chats = ((try? manager.contentsOfDirectory(atPath: sessions.path)) ?? []).filter { $0.hasSuffix(".json") }.map(sessions.appendingPathComponent)
        for url in chats + [folder.appendingPathComponent("memory.json")] {
            guard let data = try? Data(contentsOf: url), !data.starts(with: Self.mark) else { continue }
            try write(data, to: url)
        }
        guard rename(new.path, final.path) == 0 else { throw ToolError("Cannot save the key for your chats.") }
    }

    func write(_ data: Data, to url: URL) throws {
        let name = Data(url.lastPathComponent.utf8) // ties the content to its file
        guard let sealed = try AES.GCM.seal(data, using: key, authenticating: name).combined else { throw ToolError("Cannot encrypt \(url.lastPathComponent).") }
        try writePrivately(Self.mark + sealed, to: url)
    }

    func read(_ url: URL) throws -> Data {
        guard let data = try? Data(contentsOf: url) else { throw ToolError("Cannot read \(url.path).") }
        guard data.starts(with: Self.mark), let box = try? AES.GCM.SealedBox(combined: data.dropFirst(Self.mark.count)),
              let plain = try? AES.GCM.open(box, using: key, authenticating: Data(url.lastPathComponent.utf8))
        else { throw ToolError("\(url.path) was damaged, changed, or encrypted with another key. It was left as it is.") }
        return plain
    }
}
