import CryptoKit
import Foundation

/// Hashes large model artifacts without retaining the complete file in memory.
enum FileSHA256 {
    static func hex(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty else { return false }
            digest.update(data: chunk)
            return true
        }) {}
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
