import Foundation

public struct VoiceModelArtifactProvenance: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let modelID: String
    public let runtimeID: String
    public let repository: String
    public let revision: String
    public let runtimeVersion: String?

    public init(
        modelID: String,
        runtimeID: String,
        repository: String,
        revision: String,
        runtimeVersion: String?
    ) {
        self.schemaVersion = 1
        self.modelID = modelID
        self.runtimeID = runtimeID
        self.repository = repository
        self.revision = revision
        self.runtimeVersion = runtimeVersion
    }

    public var snapshotRevision: String {
        let runtime = runtimeVersion.map { ";runtime=\(runtimeID)@\($0)" } ?? ";runtime=\(runtimeID)"
        return "\(repository)@\(revision)\(runtime)"
    }
}

public enum VoiceModelArtifactProvenanceStore {
    public static let manifestFileName = "cortexa-model-provenance.json"

    public static func read(
        for modelID: String,
        runtimeID: String,
        artifactURL: URL,
        isDirectory: Bool,
        fileManager: FileManager = .default
    ) throws -> VoiceModelArtifactProvenance? {
        let url = manifestURL(for: artifactURL, isDirectory: isDirectory)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        let provenance = try JSONDecoder().decode(VoiceModelArtifactProvenance.self, from: data)
        guard provenance.schemaVersion == 1,
              provenance.modelID == modelID,
              provenance.runtimeID == runtimeID else {
            return nil
        }
        return provenance
    }

    public static func write(
        _ provenance: VoiceModelArtifactProvenance,
        for artifactURL: URL,
        isDirectory: Bool,
        fileManager: FileManager = .default
    ) throws {
        if isDirectory {
            try fileManager.createDirectory(at: artifactURL, withIntermediateDirectories: true)
        }
        let data = try JSONEncoder().encode(provenance)
        try data.write(to: manifestURL(for: artifactURL, isDirectory: isDirectory), options: .atomic)
    }

    public static func remove(
        for artifactURL: URL,
        isDirectory: Bool,
        fileManager: FileManager = .default
    ) throws {
        let url = manifestURL(for: artifactURL, isDirectory: isDirectory)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    private static func manifestURL(for artifactURL: URL, isDirectory: Bool) -> URL {
        if isDirectory {
            return artifactURL.appendingPathComponent(manifestFileName)
        }
        return artifactURL.deletingLastPathComponent()
            .appendingPathComponent("\(artifactURL.lastPathComponent).provenance.json")
    }
}
