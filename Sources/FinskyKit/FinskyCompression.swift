import Foundation
import zlib

enum FinskyCompressionError: Error, Sendable, Equatable {
    case zlib(status: Int32)
}

enum FinskyGzip {
    private static let chunkSize = 64 * 1024

    static func compress(_ data: Data) throws -> Data {
        var stream = z_stream()
        let status = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            31,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            throw FinskyCompressionError.zlib(status: status)
        }
        defer { deflateEnd(&stream) }

        var output = Data()
        try data.withUnsafeBytes { input in
            stream.next_in = UnsafeMutablePointer<Bytef>(
                mutating: input.bindMemory(to: Bytef.self).baseAddress
            )
            stream.avail_in = uInt(data.count)

            var result = Z_OK
            repeat {
                var buffer = [UInt8](repeating: 0, count: chunkSize)
                var produced = 0
                buffer.withUnsafeMutableBytes { rawBuffer in
                    stream.next_out = rawBuffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    result = deflate(&stream, Z_FINISH)
                    produced = chunkSize - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: buffer.prefix(produced))
                }
            } while result == Z_OK

            guard result == Z_STREAM_END else {
                throw FinskyCompressionError.zlib(status: result)
            }
        }

        return output
    }

    static func decompress(_ data: Data) throws -> Data {
        var stream = z_stream()
        let status = inflateInit2_(
            &stream,
            31,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            throw FinskyCompressionError.zlib(status: status)
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        try data.withUnsafeBytes { input in
            stream.next_in = UnsafeMutablePointer<Bytef>(
                mutating: input.bindMemory(to: Bytef.self).baseAddress
            )
            stream.avail_in = uInt(data.count)

            var result = Z_OK
            repeat {
                var buffer = [UInt8](repeating: 0, count: chunkSize)
                var produced = 0
                buffer.withUnsafeMutableBytes { rawBuffer in
                    stream.next_out = rawBuffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    result = inflate(&stream, Z_NO_FLUSH)
                    produced = chunkSize - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: buffer.prefix(produced))
                }

                guard result == Z_OK || result == Z_STREAM_END else {
                    throw FinskyCompressionError.zlib(status: result)
                }
            } while result != Z_STREAM_END
        }

        return output
    }

    static func decompressFile(at sourceURL: URL, to destinationURL: URL) throws -> Int64 {
        let input = try FileHandle(forReadingFrom: sourceURL)
        defer { try? input.close() }

        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let temporaryURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")
        FileManager.default.createFile(atPath: temporaryURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: temporaryURL)
        var didMove = false
        defer {
            try? output.close()
            if !didMove {
                try? FileManager.default.removeItem(at: temporaryURL)
            }
        }

        var stream = z_stream()
        let status = inflateInit2_(
            &stream,
            31,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            throw FinskyCompressionError.zlib(status: status)
        }
        defer { inflateEnd(&stream) }

        var totalWritten: Int64 = 0
        var result = Z_OK
        var reachedEnd = false

        while !reachedEnd {
            guard let inputData = try input.read(upToCount: chunkSize), !inputData.isEmpty else {
                break
            }

            try inputData.withUnsafeBytes { rawInput in
                stream.next_in = UnsafeMutablePointer<Bytef>(
                    mutating: rawInput.bindMemory(to: Bytef.self).baseAddress
                )
                stream.avail_in = uInt(inputData.count)

                repeat {
                    var buffer = [UInt8](repeating: 0, count: chunkSize)
                    let produced = buffer.withUnsafeMutableBytes { rawOutput in
                        stream.next_out = rawOutput.bindMemory(to: Bytef.self).baseAddress
                        stream.avail_out = uInt(chunkSize)
                        result = inflate(&stream, Z_NO_FLUSH)
                        return chunkSize - Int(stream.avail_out)
                    }

                    if produced > 0 {
                        try output.write(contentsOf: Data(buffer.prefix(produced)))
                        totalWritten += Int64(produced)
                    }

                    if result == Z_STREAM_END {
                        reachedEnd = true
                        break
                    }
                    guard result == Z_OK else {
                        throw FinskyCompressionError.zlib(status: result)
                    }
                } while stream.avail_in > 0
            }
        }

        guard reachedEnd else {
            throw FinskyCompressionError.zlib(status: Z_BUF_ERROR)
        }

        try output.close()
        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.moveItem(at: temporaryURL, to: destinationURL)
        didMove = true
        return totalWritten
    }
}

extension Data {
    var finskyIsGzipped: Bool {
        count >= 2 && self[startIndex] == 0x1f && self[index(after: startIndex)] == 0x8b
    }

    func finskyDecompressedIfGzipped() throws -> Data {
        finskyIsGzipped ? try FinskyGzip.decompress(self) : self
    }
}
