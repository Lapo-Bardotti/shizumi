// Prints the Sparkle public key (SUPublicEDKey) of a private key file exported by `generate_keys -x`.
// Usage: swift scripts/release/public-key.swift <file>
import CryptoKit
import Foundation

guard CommandLine.arguments.count == 2,
  let text = try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8),
  let secret = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
  secret.count == 32,
  let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: secret)
else {
  FileHandle.standardError.write(Data("Not a Sparkle private key file.\n".utf8))
  exit(1)
}
print(key.publicKey.rawRepresentation.base64EncodedString())
