import Foundation
import FoundationModels

/// Sorts pasted tasks into modes with Apple Intelligence's on-device model.
/// No account or API key, and nothing leaves the phone. Hidden on devices without Apple Intelligence.
enum Sorter {
    @Generable
    struct Sorted {
        @Guide(description: "One entry per input task, in the same order")
        var tasks: [Item]
    }

    @Generable
    struct Item {
        @Guide(description: "The task text, tidied but in the person's own words")
        var text: String
        @Guide(description: "Exactly one of the given mode names")
        var mode: String
        @Guide(description: "Exactly one of that mode's project names, or an empty string")
        var project: String
    }

    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    static func sort(_ lines: [String], modes: [(String, [String])]) async throws -> [Item] {
        let catalog = modes.map { name, projects in
            projects.isEmpty ? "- \(name)" : "- \(name) (projects: \(projects.joined(separator: ", ")))"
        }.joined(separator: "\n")

        let session = LanguageModelSession(instructions: """
            You sort a person's to-do items into their modes. Work for their job goes to a mode like Work. \
            Bills, bookings and life admin go to a mode like Admin. Side projects and app building go to a mode like Build. \
            Rest and leisure go to a mode like Off. Only use the mode and project names you are given.
            """)

        let prompt = """
            Modes:
            \(catalog)

            Tasks:
            \(lines.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
            """

        let response = try await session.respond(to: prompt, generating: Sorted.self)
        return response.content.tasks
    }
}
