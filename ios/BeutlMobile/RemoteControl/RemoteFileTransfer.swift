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

/// The desktop refused a file over the relay, as it does one over 64 MiB, and the session did not move to a direct
/// transport in time. The preview brings one.
struct RemoteFileNeedsDirectTransportError: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        String(localized: "Large videos only download while the preview is connected. Wait until it shows the live picture, then try again.")
    }
}

typealias RemoteFileHTTP = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

/// The phone's side of a file transfer to or from one desktop.
final class RemoteFileTransferClient: Sendable {
    let connection: RemoteHostConnection
    private let http: RemoteFileHTTP
    private let timeout: Duration
    private let directTimeout: Duration
    private let allowedOrigin: URL?

    /// The desktop caps transfers at 64 MiB; relay fallback keeps whole-file AES-GCM buffers bounded by the same limit.
    static let maxRelayFileSize = 64 * 1024 * 1024
    static let maxDirectFileSize = 4 * 1024 * 1024 * 1024

    /// - Parameter directTimeout: how long a file the desktop does not send over the relay waits for a direct transport.
    init(connection: RemoteHostConnection, http: @escaping RemoteFileHTTP, allowedOrigin: URL? = nil,
         timeout: Duration = .seconds(600), directTimeout: Duration = .seconds(30)) {
        self.connection = connection
        self.http = http
        self.allowedOrigin = allowedOrigin
        self.timeout = timeout
        self.directTimeout = directTimeout
    }

    static let defaultHTTP: RemoteFileHTTP = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    /// Whether a relay URL targets the account's Beutl Web origin and file-transfer route.
    static func isAllowedRelayURL(_ url: URL, origin: URL?) -> Bool {
        guard let origin,
              let scheme = url.scheme?.lowercased(), scheme == origin.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), host == origin.host?.lowercased(),
              effectivePort(url) == effectivePort(origin),
              url.path.hasPrefix("/api/v3/remote/files/") else { return false }
        return true
    }

    private static func effectivePort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    /// Uploads a file to the desktop and returns the file stored on the host.
    func upload(fileURL: URL, name: String? = nil, mediaType: String) async throws -> RemoteFileReceived {
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let fileName = (name ?? fileURL.lastPathComponent).trimmingCharacters(in: .whitespacesAndNewlines)
        let begin = try JSONValue.encode(RemoteFileUploadParams(name: fileName, mediaType: mediaType, size: size))
        let result = try await connection.request(RemoteFileMethods.uploadBegin, params: begin, timeout: timeout)
        let transfer = try decode(RemoteFileTransfer.self, from: result, method: RemoteFileMethods.uploadBegin)
        var hasher = SHA256()

        switch transfer.mode {
        case .direct:
            let chunkSize = max(1, transfer.chunkSize ?? 64 * 1024)
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            var offset = 0
            while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
                hasher.update(data: chunk)
                let params = try JSONValue.encode(RemoteFileChunkParams(
                    transferId: transfer.transferId, offset: offset, data: chunk.base64EncodedString()))
                _ = try await connection.request(RemoteFileMethods.uploadChunk, params: params, timeout: timeout)
                offset += chunk.count
            }
            guard offset == size else {
                throw RemoteRPCError(code: RemoteErrorCodes.invalidParams, message: "The file changed during upload.")
            }
        case .relay:
            guard size <= Self.maxRelayFileSize else {
                throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                     message: "The file is too large for the Beutl Web fallback (64 MiB maximum).")
            }
            guard let key = transfer.key.flatMap({ Data(base64Encoded: $0) }),
                  let url = transfer.url.flatMap(URL.init(string:)),
                  Self.isAllowedRelayURL(url, origin: allowedOrigin) else {
                throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                     message: "The desktop returned an unexpected Beutl Web file URL.")
            }
            let data = try Data(contentsOf: fileURL)
            hasher.update(data: data)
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
        let finish = try JSONValue.encode(RemoteFileFinishParams(
            transferId: transfer.transferId, sha256: hexDigest(hasher.finalize())))
        let received = try await connection.request(RemoteFileMethods.uploadFinish, params: finish, timeout: timeout)
        return try decode(RemoteFileReceived.self, from: received, method: RemoteFileMethods.uploadFinish)
    }

    /// Downloads a file the desktop offers to a local URL.
    func download(offerId: String, to destination: URL) async throws -> URL {
        let transfer = try await beginDownload(offerId: offerId)
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: temporary) }
        do {
            switch transfer.mode {
            case .direct:
                let chunkSize = max(1, transfer.chunkSize ?? 64 * 1024)
                let expectedSize = transfer.size ?? 0
                guard expectedSize >= 0, expectedSize <= Self.maxDirectFileSize else {
                    throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                         message: "The desktop returned an invalid file size.")
                }
                guard fileManager.createFile(atPath: temporary.path, contents: nil) else {
                    throw RemoteRPCError(code: RemoteErrorCodes.internalError,
                                         message: "The downloaded file could not be created.")
                }
                let handle = try FileHandle(forWritingTo: temporary)
                do {
                    var offset = 0
                    var done = expectedSize == 0
                    while offset < expectedSize {
                        let remaining = expectedSize - offset
                        let requested = min(chunkSize, remaining)
                        let params = try JSONValue.encode(RemoteFileDownloadChunkParams(
                            transferId: transfer.transferId, offset: offset, length: requested))
                        let chunkResult = try await connection.request(
                            RemoteFileMethods.downloadChunk, params: params, timeout: timeout)
                        let chunk = try decode(
                            RemoteFileDownloadChunk.self, from: chunkResult, method: RemoteFileMethods.downloadChunk)
                        guard let bytes = Data(base64Encoded: chunk.data) else {
                            throw RemoteRPCError(code: RemoteErrorCodes.internalError,
                                                 message: "The desktop sent a malformed chunk.")
                        }
                        guard bytes.count <= requested, offset + bytes.count <= expectedSize, bytes.count > 0 else {
                            throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                                 message: "The desktop sent an invalid file chunk.")
                        }
                        try handle.write(contentsOf: bytes)
                        offset += bytes.count
                        if chunk.done && offset != expectedSize {
                            throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                                 message: "The desktop ended the download early.")
                        }
                        done = chunk.done
                    }
                    guard offset == expectedSize, done else {
                        throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                             message: "The desktop did not finish the download at the advertised size.")
                    }
                    try handle.close()
                } catch {
                    try? handle.close()
                    throw error
                }
            case .relay:
                guard let key = transfer.key.flatMap({ Data(base64Encoded: $0) }),
                      let url = transfer.url.flatMap(URL.init(string:)),
                      Self.isAllowedRelayURL(url, origin: allowedOrigin) else {
                    throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                         message: "The desktop returned an unexpected Beutl Web file URL.")
                }
                if let size = transfer.size, size > Self.maxRelayFileSize {
                    throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                         message: "The file is too large for the Beutl Web fallback (64 MiB maximum).")
                }
                let (encrypted, response) = try await http(URLRequest(url: url))
                guard (200..<300).contains(response.statusCode) else {
                    throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                         message: "Beutl Web could not provide the temporary file (\(response.statusCode)).")
                }
                guard encrypted.count <= Self.maxRelayFileSize + 28 else {
                    throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                         message: "The temporary file is too large.")
                }
                let data = try decrypt(encrypted, key: SymmetricKey(data: key))
                if let expectedSize = transfer.size, data.count != expectedSize {
                    throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                         message: "The downloaded file size does not match.")
                }
                try data.write(to: temporary, options: .atomic)
            }
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        // Once the file is durably in place, completion is sent even if the caller cancelled meanwhile. This
        // deletes a relay temporary object and gives the received file a clean finish.
        let finish = try JSONValue.encode(RemoteFileFinishParams(transferId: transfer.transferId))
        let connection = self.connection
        let timeout = self.timeout
        let finishTask = Task {
            try await connection.request(RemoteFileMethods.downloadFinish, params: finish, timeout: timeout)
        }
        _ = try await finishTask.value
        return destination
    }

    /// Begins a download. The desktop refuses a file over the relay's limit while the session is on the relay, as it is
    /// for a moment after the app came back to a finished export: once the preview has taken the session to a direct
    /// transport, the desktop is asked again. Throws ``RemoteFileNeedsDirectTransportError`` when none comes in time.
    private func beginDownload(offerId: String) async throws -> RemoteFileTransfer {
        let params = try JSONValue.encode(RemoteFileDownloadParams(offerId: offerId))
        let result: JSONValue
        do {
            result = try await connection.request(RemoteFileMethods.downloadBegin, params: params, timeout: timeout)
        } catch let refusal as RemoteRPCError where refusal.code == RemoteErrorCodes.invalidParams {
            guard await connection.waitForDirectTransport(timeout: directTimeout) else {
                throw RemoteFileNeedsDirectTransportError()
            }
            result = try await connection.request(RemoteFileMethods.downloadBegin, params: params, timeout: timeout)
        }
        return try decode(RemoteFileTransfer.self, from: result, method: RemoteFileMethods.downloadBegin)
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

    private func hexDigest(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
