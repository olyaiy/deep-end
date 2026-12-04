import CryptoKit
import Foundation

// Release signing for the updater (see Updater.swift and release.sh).
// The private key never touches disk: release.sh keeps it in your login
// keychain and pipes it in on stdin.
//
//   DeepEndRelease keygen             prints a new private key (base64)
//   DeepEndRelease public-key         private key on stdin -> public key
//   DeepEndRelease sign <file>        private key on stdin -> signature of <file>

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func privateKeyFromStdin() -> Curve25519.Signing.PrivateKey {
    let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw = Data(base64Encoded: text),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("Expected a base64 private key on stdin.")
    }
    return key
}

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "keygen":
    print(Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString())
case "public-key":
    print(privateKeyFromStdin().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard let path = args.dropFirst().first,
          let data = FileManager.default.contents(atPath: path) else { fail("Usage: DeepEndRelease sign <file>") }
    let key = privateKeyFromStdin()
    guard let signature = try? key.signature(for: data) else { fail("Signing failed.") }
    print(signature.base64EncodedString())
default:
    fail("Usage: DeepEndRelease keygen | public-key | sign <file>")
}
