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
    var length: Double { (end - start) / speed }
}
struct EditingProject: Codable, Equatable {
    var clips: [Clip] = []
    var portrait: Bool? = nil
}
enum ProjectDisk {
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
    static func clean(keeping clips: [Clip]) throws {
        let root = try folder()
        let names = Set(clips.map(\.file))
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where url.lastPathComponent != "project.json" && !names.contains(url.lastPathComponent) {
            if UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil { try FileManager.default.removeItem(at: url) }
        }
    }
}
