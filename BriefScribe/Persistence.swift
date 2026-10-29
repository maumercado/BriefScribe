import Foundation

protocol MeetingPersisting: Sendable {
    func loadMeetings() async throws -> [Meeting]
    func saveMeetings(_ meetings: [Meeting]) async throws
}

actor MeetingRepository: MeetingPersisting {
    private let fileURL: URL
    private let fileManager: FileManager

    init(
        fileURL: URL = MeetingRepository.defaultFileURL(),
        fileManager: FileManager = .default
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    func loadMeetings() throws -> [Meeting] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL)
        return try Self.decoder.decode([Meeting].self, from: data)
    }

    func saveMeetings(_ meetings: [Meeting]) throws {
        let directoryURL = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        let data = try Self.encoder.encode(meetings)
        try data.write(to: fileURL, options: .atomic)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func defaultFileURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "BriefScribe", directoryHint: .isDirectory)
            .appending(path: "meetings.json")
    }
}
