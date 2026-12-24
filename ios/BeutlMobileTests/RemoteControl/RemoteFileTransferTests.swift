import CryptoKit
import Foundation
import Testing
@testable import BeutlMobile

/// Direct transfers: chunks over the session, which the desktop chooses while the session runs on a DataChannel. Only
/// they carry a file over 64 MiB (#79).
@Suite(.timeLimit(.minutes(1)))
struct RemoteFileTransferTests {
    /// The desktop's `files` methods for one file, with the checks of b-editor/beutl `src/Beutl/Services/RemoteFiles.cs`:
    /// each chunk must start where the one before it ended, so one that is lost or asked for twice fails the transfer.
    private actor FileDesk {
        static let chunkSize = 64 * 1024
        private let host: FakeHost
        private(set) var content: Data
        private(set) var offsets: [Int] = []
        /// How often the file was refused because the session was on the relay.
        private(set) var refusals = 0
        private(set) var isFinished = false
        private var written = 0

        init(host: FakeHost, content: Data = Data()) {
            self.host = host
            self.content = content
        }

        /// Answers requests until the task is cancelled. `beforeChunk` runs before the chunk with its number.
        func run(beforeChunk: @escaping @Sendable (Int) async -> Void = { _ in }) async {
            while let request = await host.received.next() {
                guard case .string(let method)? = request["method"] else { continue }
                do {
                    let params = request["params"] ?? .null
                    if method == RemoteFileMethods.uploadChunk || method == RemoteFileMethods.downloadChunk {
                        await beforeChunk(offsets.count)
                    }
                    await host.respond(to: request, result: try await answer(method, params))
                } catch {
                    await host.respondError(
                        to: request, code: RemoteErrorCodes.invalidParams, message: String(describing: error))
                }
            }
        }

        private func answer(_ method: String, _ params: JSONValue) async throws -> JSONValue {
            switch method {
            case RemoteFileMethods.uploadBegin, RemoteFileMethods.downloadBegin:
                guard await host.isDirect else {
                    refusals += 1
                    throw TimedOut(description: "The file size is not valid.")
                }
                return try JSONValue.encode(RemoteFileTransfer(
                    transferId: "t1", mode: .direct, chunkSize: Self.chunkSize, name: "Teaser.mp4",
                    mediaType: "video/mp4", size: content.count))
            case RemoteFileMethods.uploadChunk:
                let chunk = try JSONValue.decode(RemoteFileChunkParams.self, from: params)
                guard chunk.offset == content.count, let data = Data(base64Encoded: chunk.data),
                      data.count <= Self.chunkSize else { throw TimedOut(description: "The chunk is not valid.") }
                offsets.append(chunk.offset)
                content.append(data)
                return .null
            case RemoteFileMethods.uploadFinish:
                let finish = try JSONValue.decode(RemoteFileFinishParams.self, from: params)
                let digest = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
                guard finish.sha256 == digest else { throw TimedOut(description: "The file does not match.") }
                isFinished = true
                return try JSONValue.encode(RemoteFileReceived(
                    transferId: finish.transferId, id: "f1", name: "Clip.mov", mediaType: "video/quicktime",
                    size: content.count, sha256: digest, path: "/remote-control/files/f1/Clip.mov"))
            case RemoteFileMethods.downloadChunk:
                let chunk = try JSONValue.decode(RemoteFileDownloadChunkParams.self, from: params)
                guard chunk.offset == written, chunk.length <= Self.chunkSize else {
                    throw TimedOut(description: "The chunk is not valid.")
                }
                offsets.append(chunk.offset)
                let end = min(written + chunk.length, content.count)
                defer { written = end }
                return try JSONValue.encode(RemoteFileDownloadChunk(
                    data: content[written..<end].base64EncodedString(), done: end == content.count))
            case RemoteFileMethods.downloadFinish:
                guard written == content.count else { throw TimedOut(description: "The transfer has not finished.") }
                isFinished = true
                return .null
            default:
                throw TimedOut(description: "Unknown method: \(method)")
            }
        }
    }

    private static func makeFile(_ size: Int) -> Data {
        Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    }

    private func moveToDirectTransport(_ phone: FakePhone) async throws {
        let (near, far) = RemoteMemoryTransport.pair(isDirect: true)
        await phone.connection.move(to: near)
        await phone.host.serve(far)
        try await eventually("the direct transport") { phone.session?.isDirect == true }
    }

    private func makeClient(_ phone: FakePhone, directTimeout: Duration = .seconds(300)) -> RemoteFileTransferClient {
        RemoteFileTransferClient(
            connection: phone.connection, http: { _ in throw URLError(.unsupportedURL) }, directTimeout: directTimeout)
    }

    @Test(arguments: [false, true]) func downloadsInChunks(theSessionReturnsToTheRelay: Bool) async throws {
        let phone = try await FakePhone.connect(capabilities: [RemoteFileMethods.capability])
        try await moveToDirectTransport(phone)
        let content = Self.makeFile(3 * FileDesk.chunkSize + 1000)
        let desk = FileDesk(host: phone.host, content: content)
        let host = phone.host
        let serving = Task {
            await desk.run { number in
                // The stream ends in the middle: the rest follows over the relay.
                if theSessionReturnsToTheRelay, number == 1 { await host.drop() }
            }
        }
        defer { serving.cancel() }

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "Teaser.mp4")
        let url = try await makeClient(phone).download(offerId: "e1", to: destination)
        #expect(url == destination)
        #expect(try Data(contentsOf: url) == content)
        #expect(await desk.offsets == [0, 65_536, 131_072, 196_608])
        #expect(await desk.isFinished)
        #expect(phone.session?.isDirect == !theSessionReturnsToTheRelay)
        await phone.stop()
    }

    /// Another project may download its video at the same time.
    @Test func makingRoomForAVideoLeavesADownloadAlone() async throws {
        let phone = try await FakePhone.connect(capabilities: [RemoteFileMethods.capability])
        try await moveToDirectTransport(phone)
        let content = Self.makeFile(2 * FileDesk.chunkSize + 1)
        let desk = FileDesk(host: phone.host, content: content)
        let videos = ExportedVideos(directory: URL.temporaryDirectory.appending(path: "exports-\(UUID().uuidString)"))
        defer { videos.removeAll() }
        let serving = Task { await desk.run { _ in videos.removeUnused() } }
        defer { serving.cancel() }

        let video = videos.video(exportId: "e1")
        _ = try await makeClient(phone).download(offerId: "e1", to: video.url)
        #expect(try Data(contentsOf: video.url) == content)
        await phone.stop()
    }

    @Test func aFileRefusedOverTheRelayFollowsOnTheDirectTransport() async throws {
        let phone = try await FakePhone.connect(capabilities: [RemoteFileMethods.capability])
        let content = Self.makeFile(FileDesk.chunkSize + 1)
        let desk = FileDesk(host: phone.host, content: content)
        let serving = Task { await desk.run() }
        defer { serving.cancel() }
        let destination = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: destination) }

        // The app is back in the foreground and the export is finished, but the preview is still connecting.
        async let url = makeClient(phone).download(offerId: "e1", to: destination)
        try await eventually("the refusal") { await desk.refusals == 1 }
        try await moveToDirectTransport(phone)
        #expect(try Data(contentsOf: try await url) == content)
        await phone.stop()
    }

    @Test func aRefusedFileAsksForThePreviewWhenNoDirectTransportComes() async throws {
        let phone = try await FakePhone.connect(capabilities: [RemoteFileMethods.capability])
        let desk = FileDesk(host: phone.host, content: Self.makeFile(10))
        let serving = Task { await desk.run() }
        defer { serving.cancel() }
        let client = makeClient(phone, directTimeout: .milliseconds(20))
        await #expect(throws: RemoteFileNeedsDirectTransportError()) {
            _ = try await client.download(offerId: "e1", to: URL.temporaryDirectory.appending(path: "unused.mp4"))
        }
        #expect(await desk.refusals == 1)
        await phone.stop()
    }

    @Test func uploadsInChunks() async throws {
        let phone = try await FakePhone.connect(capabilities: [RemoteFileMethods.capability])
        try await moveToDirectTransport(phone)
        let desk = FileDesk(host: phone.host)
        let serving = Task { await desk.run() }
        defer { serving.cancel() }

        let content = Self.makeFile(2 * FileDesk.chunkSize + 7)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        try content.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let received = try await makeClient(phone).upload(fileURL: file, name: "Clip.mov", mediaType: "video/quicktime")
        #expect(received.id == "f1")
        #expect(await desk.content == content)
        #expect(await desk.offsets == [0, 65_536, 131_072])
        await phone.stop()
    }
}
