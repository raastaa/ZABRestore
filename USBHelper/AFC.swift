import Foundation
import CryptoKit

protocol USBStream: AnyObject {
    func write(_ data: Data) throws
    func read(_ count: Int) throws -> Data
    func close()
}

// Apple File Conduit, little endian. Only stage one IPA at a time under
// PublicStaging. No device-supplied filename is ever used for writes or cleanup.
final class Staging {
    private let stream: USBStream
    private var sequence: UInt64 = 0
    private let magic = Data("CFA6LPAA".utf8)

    init(_ stream: USBStream) { self.stream = stream }

    private func number(_ n: UInt64) -> Data {
        withUnsafeBytes(of: n.littleEndian) { Data($0) }
    }

    private func word(_ bytes: Data, _ offset: Int) -> UInt64 {
        bytes.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }

    private enum Op: UInt64 {
        case remove = 8, mkdir = 9, open = 13, write = 16, close = 20
    }

    @discardableResult
    private func exchange(_ op: Op, _ args: Data, body: Data = Data()) throws -> Data {
        sequence += 1
        var header = magic
        for value in [UInt64(40 + args.count + body.count), UInt64(40 + args.count), sequence, op.rawValue] {
            header.append(number(value))
        }
        header.append(args)
        try stream.write(header)
        if !body.isEmpty { try stream.write(body) }
        let response = try stream.read(40)
        guard response.count == 40, response.prefix(8) == magic, word(response, 8) == 48,
              (40...48).contains(word(response, 16)), word(response, 24) == sequence else {
            throw USBFault.transfer
        }
        let payload = try stream.read(8)
        guard payload.count == 8 else { throw USBFault.transfer }
        if word(response, 32) == 14, op == .open { return payload }
        guard word(response, 32) == 1 else { throw USBFault.transfer }
        let status = word(payload, 0)
        if status == 18 { throw USBFault.space }
        guard op != .open, status == 0 || (op == .mkdir && status == 16) else { throw USBFault.transfer }
        return Data()
    }

    func upload(_ file: URL, digest: String, install: (String) throws -> Void) throws {
        defer { stream.close() }
        let path = "PublicStaging/ZAB-" + UUID().uuidString + ".ipa"
        let key = Data(path.utf8) + Data([0])
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try exchange(.mkdir, Data("PublicStaging".utf8) + Data([0]))
        let remote = try exchange(.open, number(3) + key)
        var open = true
        defer {
            if open { _ = try? exchange(.close, remote) }
            _ = try? exchange(.remove, key)
        }

        var hash = SHA256()
        var size = 0
        while let block = try handle.read(upToCount: 256 * 1024), !block.isEmpty {
            size += block.count
            guard size <= Int(UInt32.max) else { throw USBFault.invalid }
            hash.update(data: block)
            try exchange(.write, remote, body: block)
        }
        open = false
        try exchange(.close, remote)
        let sent = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard size > 0, sent == digest else { throw USBFault.invalid }
        try install(path)
    }
}
