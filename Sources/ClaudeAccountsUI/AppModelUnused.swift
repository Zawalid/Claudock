extension AppModel {
    /// What the accounts hold next to when their conversations last called it. Empty until the conversations are read.
    var unusedItems: [UnusedItem] {
        guard let use = toolUse.use else { return [] }
        return RealUnused.build(
            .init(
                plugins: workspace.library.plugins, skills: workspace.library.skills, servers: workspace.library.servers,
                skillsOff: pluginFiles.skillsOff, use: use
            ),
            now: now()
        )
    }
}
