// Signs update documents for src/brand_update.rs. See docs/update.md.
//   swift res/brand/sign_update.swift keygen update-key.txt
//   swift res/brand/sign_update.swift sign update-key.txt OlbelDesk.dmg 1.5.6 https://host/OlbelDesk.dmg notes.txt out-dir
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "keygen" where args.count == 2:
    guard !FileManager.default.fileExists(atPath: args[1]) else { fail("\(args[1]) exists, not overwriting it") }
    let key = Curve25519.Signing.PrivateKey()
    let secret = key.rawRepresentation.base64EncodedString().data(using: .utf8)
    guard FileManager.default.createFile(atPath: args[1], contents: secret, attributes: [.posixPermissions: 0o600])
    else { fail("cannot write \(args[1])") }
    print("OLBEL_UPDATE_PUB_KEY=\(key.publicKey.rawRepresentation.base64EncodedString())")
case "sign" where args.count == 7:
    let secret = try String(contentsOfFile: args[1], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw = Data(base64Encoded: secret) else { fail("bad key file") }
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    let package = try Data(contentsOf: URL(fileURLWithPath: args[2]), options: .mappedIfSafe)
    let sha256 = SHA256.hash(data: package).map { String(format: "%02x", $0) }.joined()
    let day = ISO8601DateFormatter()
    day.formatOptions = [.withFullDate]
    let document: [String: Any] = [
        "schema": 1, "app": "com.olbel.desk", "version": args[3], "published_at": day.string(from: Date()),
        "notes": try String(contentsOfFile: args[5], encoding: .utf8),
        "packages": [["platform": "macos", "arch": "arm64", "url": args[4], "size": package.count, "sha256": sha256]],
    ]
    let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    let signature = try key.signature(for: "olbel Desk update v1\n".data(using: .utf8)! + data)
    let out = URL(fileURLWithPath: args[6], isDirectory: true)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    try data.write(to: out.appendingPathComponent("desktop-update.json"))
    try signature.base64EncodedString().write(to: out.appendingPathComponent("desktop-update.json.sig"), atomically: true, encoding: .utf8)
    print("wrote desktop-update.json and desktop-update.json.sig to \(out.path)")
default:
    fail("usage: keygen <key file> | sign <key file> <dmg> <version> <dmg url> <notes file> <out dir>")
}
