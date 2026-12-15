// Signs an update so Meldryn will install it, and prints the signature.
//   swift scripts/sign-update.swift key            makes the key pair (once) and prints the public half
//   swift scripts/sign-update.swift sign file.zip  prints the file's signature
// The private key lives outside the repository, in ~/.config/meldryn/update-key.
import CryptoKit
import Foundation

let keyFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/meldryn/update-key")
func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }
func load() -> Curve25519.Signing.PrivateKey? {
    guard let t = try? String(contentsOf: keyFile, encoding: .utf8), let d = Data(base64Encoded: t.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
    return try? Curve25519.Signing.PrivateKey(rawRepresentation: d)
}
let args = CommandLine.arguments.dropFirst()
switch args.first {
case "key":
    var key = load()
    if key == nil {
        guard !FileManager.default.fileExists(atPath: keyFile.path) else { fail("There is a key file but it can't be read: \(keyFile.path)") }
        let new = Curve25519.Signing.PrivateKey()
        try FileManager.default.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: keyFile.path, contents: new.rawRepresentation.base64EncodedData(), attributes: [.posixPermissions: 0o600]) else { fail("Couldn't write the key") }
        key = new
    }
    print(key!.publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard let path = args.dropFirst().first, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { fail("Which file?") }
    guard let key = load() else { fail("No signing key at \(keyFile.path)") }
    print(try key.signature(for: data).base64EncodedString())
default: fail("Use: key, or sign <file>")
}
