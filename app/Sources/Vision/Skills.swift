import AppKit
import SwiftUI

/// The core's `skills.list`: the folders under `skills` in the data folder.
struct SkillList: Decodable, Sendable {
    struct Skill: Decodable, Sendable, Identifiable, Hashable {
        var name: String
        var description: String
        /// Why the assistant is not offered it.
        var error: String?
        var id: String { name }
    }

    var folder: String
    var skills: [Skill]
}

extension AppModel {
    func loadSkills() async {
        guard let core else { return }
        skills = try? await core.call("skills.list")
    }

    func openSkillsFolder() {
        guard let path = skills?.folder else { return }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }
}

struct SkillsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let skills = model.skills?.skills ?? []
            if skills.isEmpty {
                Text("No skills yet. A skill is a folder with a SKILL.md in it.").font(.vMeta).foregroundStyle(P.textSecondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(skills.enumerated()), id: \.element.id) { index, skill in
                        if index > 0 { Rectangle().fill(P.border).frame(height: 1) }
                        row(skill)
                    }
                }
                .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.base))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
            }
            HStack(spacing: 8) {
                Button("Open skills folder") { model.openSkillsFolder() }.buttonStyle(ActionButtonStyle())
                Button("Reload") { Task { await model.loadSkills() } }.buttonStyle(ActionButtonStyle())
            }
        }
        // The folder is edited outside Vision, so look again each time this is shown.
        .task { if Snapshotter.folder == nil { await model.loadSkills() } }
    }

    private func row(_ skill: SkillList.Skill) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(skill.name).font(.system(size: 13, weight: .semibold))
                if let error = skill.error {
                    Text(error).font(.vMeta).foregroundStyle(P.caution).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(skill.description).font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Tag(text: skill.error == nil ? "Offered" : "Not offered", active: skill.error == nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
