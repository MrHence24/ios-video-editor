import Foundation
import AVFoundation

struct Clip: Codable, Identifiable, Equatable {
    var id = UUID()
    var file: String
    var duration: Double
    var start: Double = 0
    var end: Double
    var speed: Double = 1
    var muted: Bool = false
    var rotation: Int? = nil
    var flipped: Bool? = nil
    var zoom: Double? = nil
    var panX: Double? = nil
    var panY: Double? = nil
    var still: Bool? = nil
    var volume: Double? = nil
    var fadeIn: Double? = nil
    var fadeOut: Double? = nil
    var length: Double { (end - start) / speed }
}
struct AudioLayer: Codable, Identifiable, Equatable {
    var id = UUID()
    var file: String
    var name: String
    var sourceStart: Double = 0
    var sourceDuration: Double
    var offset: Double = 0
    var volume: Double = 1
    var muted: Bool = false
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    var speed: Double = 1
}
struct EditingProject: Codable, Equatable {
    var clips: [Clip] = []
    var portrait: Bool? = nil
    var audio: [AudioLayer]? = nil
    var mediaNames: [String] { clips.map(\.file) + (audio ?? []).map(\.file) }
}
struct NamedProject: Codable, Identifiable {
    var id = UUID()
    var name: String
    var project: EditingProject
}
struct ProjectLibrary: Codable {
    var entries: [NamedProject]
    var active: UUID
}
enum ProjectDisk {
    static func library() throws -> ProjectLibrary {
        let url = try folder().appendingPathComponent("library.json")
        if FileManager.default.fileExists(atPath: url.path) {
            return try JSONDecoder().decode(ProjectLibrary.self, from: Data(contentsOf: url))
        }
        let entry = NamedProject(name: "My Project", project: try load())
        let result = ProjectLibrary(entries: [entry], active: entry.id)
        try saveLibrary(result)
        return result
    }
    static func saveLibrary(_ library: ProjectLibrary) throws {
        try JSONEncoder().encode(library).write(to: folder().appendingPathComponent("library.json"), options: .atomic)
    }
    static func folder() throws -> URL {
        let url = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("EditorProject", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static func load() throws -> EditingProject {
        let url = try folder().appendingPathComponent("project.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return EditingProject() }
        return try JSONDecoder().decode(EditingProject.self, from: Data(contentsOf: url))
    }
    static func save(_ project: EditingProject) throws {
        try JSONEncoder().encode(project).write(to: folder().appendingPathComponent("project.json"), options: .atomic)
    }
    static func clean(keeping namesToKeep: [String]) throws {
        let root = try folder()
        let names = Set(namesToKeep)
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where url.lastPathComponent != "project.json" && !names.contains(url.lastPathComponent) {
            if UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil { try FileManager.default.removeItem(at: url) }
        }
    }
}
