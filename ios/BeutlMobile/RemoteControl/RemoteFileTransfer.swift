import CryptoKit
import Foundation

/// The file transfer methods (`files`), which move bounded chunks directly or through encrypted Beutl Web storage.
enum RemoteFileMethods {
    static let capability = "files"
    static let uploadBegin = "files/uploadBegin"
    static let uploadChunk = "files/uploadChunk"
    static let uploadFinish = "files/uploadFinish"
    static let downloadBegin = "files/downloadBegin"
    static let downloadChunk = "files/downloadChunk"
    static let downloadFinish = "files/downloadFinish"
}

typealias RemoteFileHTTP = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

/// The phone's side of a file transfer to or from one desktop.
final class RemoteFileTransferClient: Sendable {
    let connection: RemoteHostConnection
    private let http: RemoteFileHTTP
    private let timeout: Duration

    init(connection: RemoteHostConnection, http: @escaping RemoteFileHTTP,
         timeout: Duration = .seconds(600)) {
        self.connection = connection
        self.http = http
        self.timeout = timeout
    }

    static let defaultHTTP: RemoteFileHTTP = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    /// Uploads a file to the desktop and returns the file stored on the host.
    func upload(fileURL: URL, name: String? = nil, mediaType: String) async throws -> RemoteFileReceived {
        let data = try Data(contentsOf: fileURL)
        let fileName = name ?? fileURL.lastPathComponent
        let fileNameUTF8 = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let begin = try JSONValue.encode(RemoteFileUploadParams(
            name: fileNameUTF8, mediaType: mediaType, size: data.count))
        let result = try await connection.request(RemoteFileMethods.uploadBegin, params: begin, timeout: timeout)
        let transfer = try decode(RemoteFileTransfer.self, from: result, method: RemoteFileMethods.uploadBegin)
        let sha256 = hexDigest(data)
        switch transfer.mode {
        case .direct:
            let chunkSize = max(1, transfer.chunkSize ?? 64 * 1024)
            var offset = 0
            while offset < data.count {
                let end = min(data.count, offset + chunkSize)
                let chunk = data.subdata(in: offset..<end).base64EncodedString()
                let params = try JSONValue.encode(RemoteFileChunkParams(
                    transferId: transfer.transferId, offset: offset, data: chunk))
                _ = try await connection.request(RemoteFileMethods.uploadChunk, params: params, timeout: timeout)
                offset = end
            }
        case .relay:
            guard let key = transfer.key.flatMap({ Data(base64Encoded: $0) }),
                  let url = transfer.url.flatMap(URL.init(string:)) else {
                throw RemoteRPCError(code: RemoteErrorCodes.internalError, message: "The transfer is missing its Beutl Web settings.")
            }
            let encrypted = try encrypt(data, key: SymmetricKey(data: key))
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.httpBody = encrypted
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let (_, response) = try await http(request)
            guard (200..<300).contains(response.statusCode) else {
                throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                     message: "Beutl Web rejected the temporary file (\(response.statusCode)).")
            }
        }
        let finish = try JSONValue.encode(RemoteFileFinishParams(transferId: transfer.transferId, sha256: sha256))
        let received = try await connection.request(RemoteFileMethods.uploadFinish, params: finish, timeout: timeout)
        return try decode(RemoteFileReceived.self, from: received, method: RemoteFileMethods.uploadFinish)
    }

    /// Downloads a file the desktop offers to a local URL.
    func download(offerId: String, to destination: URL) async throws -> URL {
        let begin = try JSONValue.encode(RemoteFileDownloadParams(offerId: offerId))
        let result = try await connection.request(RemoteFileMethods.downloadBegin, params: begin, timeout: timeout)
        let transfer = try decode(RemoteFileTransfer.self, from: result, method: RemoteFileMethods.downloadBegin)
        let data: Data
        switch transfer.mode {
        case .direct:
            let chunkSize = max(1, transfer.chunkSize ?? 64 * 1024)
            var assembled = Data()
            var offset = 0
            var done = false
            while !done {
                let params = try JSONValue.encode(RemoteFileDownloadChunkParams(
                    transferId: transfer.transferId, offset: offset, length: chunkSize))
                let chunkResult = try await connection.request(
                    RemoteFileMethods.downloadChunk, params: params, timeout: timeout)
                let chunk = try decode(
                    RemoteFileDownloadChunk.self, from: chunkResult, method: RemoteFileMethods.downloadChunk)
                guard let bytes = Data(base64Encoded: chunk.data) else {
                    throw RemoteRPCError(code: RemoteErrorCodes.internalError,
                                         message: "The desktop sent a malformed chunk.")
                }
                assembled.append(bytes)
                offset += bytes.count
                done = chunk.done
            }
            data = assembled
        case .relay:
            guard let key = transfer.key.flatMap({ Data(base64Encoded: $0) }),
                  let url = transfer.url.flatMap(URL.init(string:)) else {
                throw RemoteRPCError(code: RemoteErrorCodes.internalError, message: "The transfer is missing its Beutl Web settings.")
            }
            let (encrypted, response) = try await http(URLRequest(url: url))
            guard (200..<300).contains(response.statusCode) else {
                throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                     message: "Beutl Web could not provide the temporary file (\(response.statusCode)).")
            }
            data = try decrypt(encrypted, key: SymmetricKey(data: key))
        }
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        let finish = try JSONValue.encode(RemoteFileFinishParams(transferId: transfer.transferId))
        _ = try await connection.request(RemoteFileMethods.downloadFinish, params: finish, timeout: timeout)
        return destination
    }

    private func decode<T: Decodable>(_ type: T.Type, from value: JSONValue, method: String) throws -> T {
        do { return try JSONValue.decode(type, from: value) }
        catch {
            throw RemoteRPCError(code: RemoteErrorCodes.internalError,
                                 message: "\(method) returned an unexpected result.")
        }
    }

    private func encrypt(_ data: Data, key: SymmetricKey) throws -> Data {
        let sealed = try AES.GCM.seal(data, using: key)
        var combined = Data()
        sealed.nonce.withUnsafeBytes { combined.append(contentsOf: $0) }
        combined.append(sealed.ciphertext)
        combined.append(sealed.tag)
        return combined
    }

    private func decrypt(_ data: Data, key: SymmetricKey) throws -> Data {
        guard data.count >= 28 else {
            throw RemoteRPCError(code: RemoteErrorCodes.invalidParams, message: "The temporary file is malformed.")
        }
        let nonce = data.prefix(12)
        let tag = data.suffix(16)
        let ciphertext = data.dropFirst(12).dropLast(16)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                 message: "The temporary file could not be decrypted.")
        }
    }

    private func hexDigest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
