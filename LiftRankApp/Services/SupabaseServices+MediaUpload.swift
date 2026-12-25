import AVFoundation
import CryptoKit
import Foundation
import Supabase

enum LiftVideoPolicy {
    static let maximumDuration: TimeInterval = 30
    static let maximumFileSize = 50 * 1_024 * 1_024

    static func allows(duration: TimeInterval) -> Bool {
        duration.isFinite && duration > 0 && duration <= maximumDuration
    }

    static func validateFileSize(_ byteCount: Int) throws {
        guard byteCount > 0 else { throw LiftVideoPolicyError.emptyFile }
        guard byteCount <= maximumFileSize else { throw LiftVideoPolicyError.tooLarge }
    }

    @discardableResult
    static func validateDuration(of url: URL) async throws -> TimeInterval {
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw LiftVideoPolicyError.unplayable }
        guard allows(duration: duration) else { throw LiftVideoPolicyError.tooLong }
        return duration
    }

    static func validatedFileSize(of url: URL) throws -> Int {
        let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try validateFileSize(fileSize)
        return fileSize
    }
}

enum LiftVideoPolicyError: LocalizedError {
    case unplayable
    case tooLong
    case emptyFile
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .unplayable: "Choose a playable video longer than zero seconds."
        case .tooLong: "Videos must be 30 seconds or shorter."
        case .emptyFile: "That video is empty. Choose another video."
        case .tooLarge: "Videos must be 50 MB or smaller."
        }
    }
}

enum LiftVideoAttachmentError: LocalizedError, Equatable {
    case alreadyAttached
    case unconfirmed
    case originalVideoRequired
    case attemptUnavailable

    var errorDescription: String? {
        switch self {
        case .alreadyAttached:
            "Your lift already has a proof video. Your local video was kept."
        case .unconfirmed:
            "Your lift is saved, but the video could not be confirmed. Refresh before trying again."
        case .originalVideoRequired:
            "Choose the original video to retry this upload."
        case .attemptUnavailable:
            "Your lift is saved. The original video upload could not be recovered."
        }
    }
}

private struct MediaDTO: Codable {
    let id: UUID; let ownerID: UUID; let storagePath: String; let contentType: String; let byteCount: Int; let createdAt: Date
    enum CodingKeys: String, CodingKey { case id; case ownerID = "owner_id", storagePath = "storage_path", contentType = "content_type", byteCount = "byte_count", createdAt = "created_at" }
}
@MainActor
final class SupabaseMediaUploadService: MediaUploadService {
    private let client: SupabaseClient
    private let fetch: PostgrestClient.FetchHandler
    private let storageSession: StorageHTTPSession
    private let recoveryRoot: URL?
    private var activeAttempts: Set<URL> = []
    private var attemptIndex: (ownerID: UUID, attempts: [LiftVideoUploadAttempt])?

    init(
        client: SupabaseClient,
        fetch: @escaping PostgrestClient.FetchHandler = { try await URLSession.shared.data(for: $0) },
        storageSession: StorageHTTPSession = .init(),
        recoveryRoot: URL? = nil
    ) {
        self.client = client
        self.fetch = fetch
        self.storageSession = storageSession
        self.recoveryRoot = recoveryRoot
    }

    func stageLiftVideo(localURL: URL, for submission: LiftSubmission, workoutPR: WorkoutPRCandidate?) async throws {
        do {
            let ownerID = submission.userID
            guard try await client.auth.session.user.id == ownerID else {
                throw LiftRankServiceError.sessionExpired
            }
            let directory = try attemptDirectory(ownerID: ownerID).appendingPathComponent(submission.id.uuidString, isDirectory: true)
            guard activeAttempts.insert(directory).inserted else { throw LiftVideoAttachmentError.unconfirmed }
            defer { activeAttempts.remove(directory) }
            var payload = submission
            payload.localVideoURL = nil
            _ = try await prepareAttempt(
                from: localURL, in: directory, liftID: submission.id, ownerID: ownerID,
                submission: payload, workoutPR: workoutPR
            )
        } catch let error as LiftVideoAttachmentError {
            throw error
        } catch let error as LiftVideoPolicyError {
            throw LiftRankServiceError.invalidInput(error.localizedDescription)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func stagedLiftVideo(ownerID: UUID, liftID: UUID) throws -> StagedLiftVideo? {
        let directory = try attemptDirectory(ownerID: ownerID).appendingPathComponent(liftID.uuidString, isDirectory: true)
        guard let attempt = try readAttempt(in: directory, ownerID: ownerID, liftID: liftID),
              let submission = attempt.submission else { return nil }
        return StagedLiftVideo(
            submission: submission, liftWasConfirmed: attempt.liftWasConfirmed == true, workoutPR: attempt.workoutPR,
            attemptedAssetID: attempt.uploadStarted == true || attempt.confirmed ? attempt.assetID : nil
        )
    }

    func confirmStagedLiftVideo(ownerID: UUID, liftID: UUID) throws {
        let directory = try attemptDirectory(ownerID: ownerID).appendingPathComponent(liftID.uuidString, isDirectory: true)
        guard var attempt = try readAttempt(in: directory, ownerID: ownerID, liftID: liftID),
              attempt.submission != nil, attempt.liftWasConfirmed != true else { return }
        attempt.liftWasConfirmed = true
        try saveAttempt(attempt, in: directory)
    }

    func uploadLiftVideo(
        localURL: URL, liftID: UUID, ownerID: UUID, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LiftMediaAsset {
        try await uploadLiftVideo(localURL: localURL, liftID: liftID, ownerID: ownerID, currentAssetID: nil, requiresSavedAttempt: false, progress: progress)
    }

    func resumeLiftVideo(
        localURL: URL?, liftID: UUID, ownerID: UUID, currentAssetID: UUID?, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LiftMediaAsset {
        try await uploadLiftVideo(localURL: localURL, liftID: liftID, ownerID: ownerID, currentAssetID: currentAssetID, requiresSavedAttempt: true, progress: progress)
    }

    func pendingLiftVideos(ownerID: UUID) -> [PendingLiftVideo] {
        savedAttempts(ownerID: ownerID).compactMap { attempt in
            guard !attempt.confirmed, attempt.workoutPR == nil else { return nil }
            return PendingLiftVideo(id: attempt.liftID, createdAt: attempt.createdAt)
        }
    }

    func stagedWorkoutPRVideos(ownerID: UUID) -> [StagedWorkoutPRVideo] {
        savedAttempts(ownerID: ownerID).compactMap { attempt in
            guard let candidate = attempt.workoutPR else { return nil }
            return StagedWorkoutPRVideo(
                liftID: attempt.liftID, candidate: candidate, createdAt: attempt.createdAt,
                liftWasConfirmed: attempt.liftWasConfirmed == true, videoWasConfirmed: attempt.confirmed
            )
        }
    }

    private func savedAttempts(ownerID: UUID) -> [LiftVideoUploadAttempt] {
        if let attemptIndex, attemptIndex.ownerID == ownerID { return attemptIndex.attempts }
        guard let ownerDirectory = try? attemptDirectory(ownerID: ownerID),
              let directories = try? FileManager.default.contentsOfDirectory(
                at: ownerDirectory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
              ) else { return [] }
        let attempts = directories.compactMap { directory -> LiftVideoUploadAttempt? in
            guard let liftID = UUID(uuidString: directory.lastPathComponent) else { return nil }
            return try? readAttempt(in: directory, ownerID: ownerID, liftID: liftID)
        }.sorted { $0.createdAt > $1.createdAt }
        attemptIndex = (ownerID, attempts)
        return attempts
    }

    func clearLiftVideoRecovery(ownerID: UUID, liftID: UUID?) {
        guard let ownerDirectory = try? attemptDirectory(ownerID: ownerID) else { return }
        let directory = liftID.map { ownerDirectory.appendingPathComponent($0.uuidString, isDirectory: true) } ?? ownerDirectory
        activeAttempts = activeAttempts.filter { $0 != directory && $0.deletingLastPathComponent() != directory }
        if attemptIndex?.ownerID == ownerID { attemptIndex = nil }
        try? FileManager.default.removeItem(at: directory)
    }

    private func uploadLiftVideo(
        localURL: URL?, liftID: UUID, ownerID: UUID, currentAssetID: UUID?, requiresSavedAttempt: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LiftMediaAsset {
        do {
            if let localURL {
                let sourceSize = try localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                try LiftVideoPolicy.validateFileSize(sourceSize)
            }
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            let storage = storageClient(headers: database.configuration.headers).from("lift-videos")
            let directory = try attemptDirectory(ownerID: ownerID).appendingPathComponent(liftID.uuidString, isDirectory: true)
            guard activeAttempts.insert(directory).inserted else { throw LiftVideoAttachmentError.unconfirmed }
            defer { activeAttempts.remove(directory) }

            let existing = try readAttempt(in: directory, ownerID: ownerID, liftID: liftID)
            if let currentAssetID, currentAssetID != existing?.assetID {
                throw LiftVideoAttachmentError.alreadyAttached
            }
            var attempt: LiftVideoUploadAttempt
            if let existing {
                if let localURL {
                    guard try LiftVideoUploadAttempt.digest(of: localURL) == existing.sourceDigest else {
                        throw LiftVideoAttachmentError.originalVideoRequired
                    }
                }
                attempt = existing
            } else {
                guard !requiresSavedAttempt, let localURL else { throw LiftVideoAttachmentError.attemptUnavailable }
                attempt = try await prepareAttempt(from: localURL, in: directory, liftID: liftID, ownerID: ownerID)
            }

            // Confirmed attempts retain only the receipt identifiers. A replay can verify
            // the same attachment without restoring a deleted or replaced object.
            let preparedURL = directory.appendingPathComponent(attempt.preparedFilename)
            let onlyConfirm = attempt.confirmed || currentAssetID == attempt.assetID
            if !onlyConfirm {
                var shouldUpload = true
                if existing?.uploadStarted != false, existing != nil {
                    do {
                        let uploaded = try await storage.download(path: attempt.storagePath)
                        guard uploaded.count == attempt.byteCount,
                              LiftVideoUploadAttempt.digest(uploaded) == attempt.preparedDigest else {
                            throw LiftVideoAttachmentError.unconfirmed
                        }
                        shouldUpload = false
                    } catch let error as StorageError where error.statusCode == "404" {
                        // A confirmed missing object can be written at its original path.
                    } catch let error as HTTPError where error.response.statusCode == 404 {
                        // Some Storage versions return an unstructured missing-object response.
                    }
                }
                if shouldUpload {
                    guard try LiftVideoUploadAttempt.digest(of: preparedURL) == attempt.preparedDigest else {
                        throw LiftVideoAttachmentError.unconfirmed
                    }
                    try Task.checkCancellation()
                    guard activeAttempts.contains(directory) else { throw CancellationError() }
                    attempt.uploadStarted = true
                    try saveAttempt(attempt, in: directory)
                    _ = try await storage.upload(
                        attempt.storagePath, fileURL: preparedURL,
                        options: FileOptions(cacheControl: "3600", contentType: attempt.contentType, upsert: false)
                    )
                }
            }
            try Task.checkCancellation()
            guard activeAttempts.contains(directory) else { throw CancellationError() }
            progress(0.9)
            let parameters = CompleteMediaParameters(
                assetID: attempt.assetID, liftID: liftID, expectedAssetID: onlyConfirm ? attempt.assetID : nil, storagePath: attempt.storagePath,
                contentType: attempt.contentType, byteCount: attempt.byteCount
            )
            let dto = try await finalizeAttachment(parameters, ownerID: ownerID, database: database)
            guard activeAttempts.contains(directory) else { throw CancellationError() }
            attempt.confirmed = true
            try saveAttempt(attempt, in: directory)
            try? FileManager.default.removeItem(at: preparedURL)
            progress(1)
            return .init(id: dto.id, ownerID: dto.ownerID, storagePath: dto.storagePath, contentType: dto.contentType, byteCount: dto.byteCount, createdAt: dto.createdAt)
        } catch let error as LiftVideoAttachmentError {
            throw error
        } catch let error as LiftVideoPolicyError {
            throw LiftRankServiceError.invalidInput(error.localizedDescription)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func attemptDirectory(ownerID: UUID) throws -> URL {
        let root = try recoveryRoot ?? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("LiftVideoAttempts", isDirectory: true)
        let project = LiftVideoUploadAttempt.digest(Data(client.storage.configuration.url.absoluteString.utf8))
        return root.appendingPathComponent(project, isDirectory: true).appendingPathComponent(ownerID.uuidString, isDirectory: true)
    }

    private func readAttempt(in directory: URL, ownerID: UUID, liftID: UUID) throws -> LiftVideoUploadAttempt? {
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        let attempt: LiftVideoUploadAttempt
        do {
            attempt = try JSONDecoder().decode(
                LiftVideoUploadAttempt.self, from: Data(contentsOf: directory.appendingPathComponent("attempt.json"))
            )
        } catch {
            throw LiftVideoAttachmentError.attemptUnavailable
        }
        guard attempt.ownerID == ownerID, attempt.liftID == liftID,
              ["mov", "mp4"].contains(attempt.preparedExtension),
              (1...LiftVideoPolicy.maximumFileSize).contains(attempt.byteCount),
              attempt.submission.map({ $0.userID == ownerID && $0.id == liftID }) ?? true else {
            throw LiftVideoAttachmentError.attemptUnavailable
        }
        return attempt
    }

    private func saveAttempt(_ attempt: LiftVideoUploadAttempt, in directory: URL) throws {
        try JSONEncoder().encode(attempt).write(
            to: directory.appendingPathComponent("attempt.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        if attemptIndex?.ownerID == attempt.ownerID { attemptIndex = nil }
    }

    private func prepareAttempt(
        from source: URL, in directory: URL, liftID: UUID, ownerID: UUID,
        submission: LiftSubmission? = nil, workoutPR: WorkoutPRCandidate? = nil
    ) async throws -> LiftVideoUploadAttempt {
        let fileManager = FileManager.default
        let temporary = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: temporary) }
        let sourceExtension = source.pathExtension.lowercased() == "mp4" ? "mp4" : "mov"
        let snapshot = temporary.appendingPathComponent("source.\(sourceExtension)")
        try fileManager.copyItem(at: source, to: snapshot)
        let sourceBytes = try snapshot.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try LiftVideoPolicy.validateFileSize(sourceBytes)
        let duration = try await LiftVideoPolicy.validateDuration(of: snapshot)
        let prepared = try await preparedUploadURL(for: snapshot, byteCount: sourceBytes)
        defer { if prepared != snapshot { try? fileManager.removeItem(at: prepared) } }
        let count = try prepared.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try LiftVideoPolicy.validateFileSize(count)
        let attempt = try LiftVideoUploadAttempt(
            ownerID: ownerID, liftID: liftID, assetID: UUID(), createdAt: .now,
            sourceDigest: LiftVideoUploadAttempt.digest(of: snapshot), sourceDuration: duration,
            preparedDigest: LiftVideoUploadAttempt.digest(of: prepared),
            preparedExtension: prepared.pathExtension, byteCount: count, confirmed: false,
            submission: submission, liftWasConfirmed: false, uploadStarted: false, workoutPR: workoutPR
        )
        let preparedURL = temporary.appendingPathComponent(attempt.preparedFilename)
        try fileManager.moveItem(at: prepared, to: preparedURL)
        if prepared != snapshot { try fileManager.removeItem(at: snapshot) }
        try fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: preparedURL.path)
        try saveAttempt(attempt, in: temporary)
        let parent = directory.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        var excludedParent = parent
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excludedParent.setResourceValues(values)
        try Task.checkCancellation()
        guard activeAttempts.contains(directory) else { throw CancellationError() }
        try fileManager.moveItem(at: temporary, to: directory)
        return attempt
    }

    private func finalizeAttachment(
        _ parameters: CompleteMediaParameters, ownerID: UUID, database: PostgrestClient
    ) async throws -> MediaDTO {
        // After a lost response, only retry the same asset and the same attach-only precondition.
        for isRetry in [false, true] {
            do {
                let receipt: MediaDTO = try await database.rpc("complete_lift_media_upload_if_current", params: parameters)
                    .single().execute().value
                guard receipt.id == parameters.assetID, receipt.ownerID == ownerID,
                      receipt.storagePath == parameters.storagePath, receipt.contentType == parameters.contentType,
                      receipt.byteCount == parameters.byteCount else {
                    throw LiftVideoAttachmentError.unconfirmed
                }
                return receipt
            } catch let error as PostgrestError where error.code == "40001" {
                throw LiftVideoAttachmentError.alreadyAttached
            } catch {
                let transient = (error is URLError && (error as? URLError)?.code != .cancelled)
                    || ((error as? HTTPError)?.response.statusCode ?? 0) >= 500
                guard !isRetry, !Task.isCancelled, transient else {
                    throw LiftVideoAttachmentError.unconfirmed
                }
            }
        }
        throw LiftVideoAttachmentError.unconfirmed
    }

    func signedPlaybackURL(assetID: UUID) async throws -> URL {
        do {
            let viewerID = try await client.auth.session.user.id
            return try await signedPlaybackURL(assetID: assetID, viewerID: viewerID)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func signedPlaybackURL(assetID: UUID, viewerID: UUID) async throws -> URL {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID, fetch: fetch)
            let dto: MediaDTO = try await database.rpc("get_lift_media_for_playback", params: ["asset_id": assetID])
                .single().execute().value
            // Keep playback authorization and signing on the same captured viewer token.
            let storage = storageClient(headers: database.configuration.headers)
            return try await storage.from("lift-videos").createSignedURL(path: dto.storagePath, expiresIn: 300)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func storageClient(headers: [String: String]) -> SupabaseStorageClient {
        let configuration = client.storage.configuration
        return SupabaseStorageClient(configuration: StorageClientConfiguration(
            url: configuration.url, headers: headers, encoder: configuration.encoder,
            decoder: configuration.decoder, session: storageSession, logger: configuration.logger,
            useNewHostname: configuration.useNewHostname
        ))
    }

    private func preparedUploadURL(for sourceURL: URL, byteCount: Int) async throws -> URL {
        guard byteCount > 45 * 1_024 * 1_024 else { return sourceURL }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lift-upload-\(UUID().uuidString.lowercased())")
            .appendingPathExtension("mp4")
        guard let exporter = AVAssetExportSession(
            asset: AVURLAsset(url: sourceURL),
            presetName: AVAssetExportPreset1280x720
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        await withCheckedContinuation { continuation in
            exporter.exportAsynchronously { continuation.resume() }
        }
        guard exporter.status == .completed else {
            try? FileManager.default.removeItem(at: outputURL)
            throw exporter.error ?? CocoaError(.fileWriteUnknown)
        }
        return outputURL
    }
}

private struct LiftVideoUploadAttempt: Codable {
    let ownerID: UUID
    let liftID: UUID
    let assetID: UUID
    let createdAt: Date
    let sourceDigest: String
    let sourceDuration: TimeInterval
    let preparedDigest: String
    let preparedExtension: String
    let byteCount: Int
    var confirmed: Bool
    var submission: LiftSubmission?
    var liftWasConfirmed: Bool?
    var uploadStarted: Bool?
    var workoutPR: WorkoutPRCandidate?

    var preparedFilename: String { "prepared.\(preparedExtension)" }
    var contentType: String { preparedExtension == "mp4" ? "video/mp4" : "video/quicktime" }
    var storagePath: String {
        "\(ownerID.uuidString.lowercased())/\(liftID.uuidString.lowercased())/\(assetID.uuidString.lowercased()).\(preparedExtension)"
    }

    static func digest(of file: URL) throws -> String {
        try digest(Data(contentsOf: file, options: .mappedIfSafe))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private struct CompleteMediaParameters: Encodable {
    let assetID: UUID; let liftID: UUID; let expectedAssetID: UUID?; let storagePath: String; let contentType: String; let byteCount: Int
    enum CodingKeys: String, CodingKey {
        case assetID = "target_asset_id", liftID = "target_lift_id"
        case expectedAssetID = "expected_asset_id"
        case storagePath = "uploaded_storage_path", contentType = "uploaded_content_type", byteCount = "uploaded_byte_count"
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(assetID, forKey: .assetID)
        try fields.encode(liftID, forKey: .liftID)
        try fields.encode(expectedAssetID, forKey: .expectedAssetID)
        try fields.encode(storagePath, forKey: .storagePath)
        try fields.encode(contentType, forKey: .contentType)
        try fields.encode(byteCount, forKey: .byteCount)
    }
}
