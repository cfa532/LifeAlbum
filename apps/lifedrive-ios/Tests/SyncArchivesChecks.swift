import Foundation

/// A small simulator executable using the production archive index and models.
/// Fixtures stay in memory; this never connects to a node or changes its files.
@main
enum SyncArchivesChecks {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }

    static func object(_ path: String, folder: Bool = true) -> DriveObject {
        DriveObject(.map([
            "path": .string(path),
            "kind": .string(folder ? "folder" : "file"),
            "parent_path": .string((path as NSString).deletingLastPathComponent)
        ]))!
    }

    static func main() {
        let empty = SyncArchives.apps(in: [], currentDeviceRoot: "")
        require(empty.map(\.name) == ["Photos", "Files", "WeChat"], "Built-in entries must remain visible before first sync")
        require(empty.allSatisfy { $0.archives.isEmpty }, "Browsing must not invent backup folders")
        print("PASS: empty entries without invented archives")

        let current = "/Phone sync ffffffff"
        let other = "/Phone sync aaaaaaaa"
        let fixtures = [
            object(other), object(other + "/Photos"), object(other + "/Files"),
            object(current), object(current + "/Photos"), object(current + "/Files"),
            object(current + "/Photos/image.jpg", folder: false),
            object(current + "/Files/Selected folder"),
            object(current + "/Files/Selected folder/LINE"),
            object(current + "/iOS"), object(current + "/iOS/Photos"), object(current + "/iOS/Files"),
            object(other + "/WeChat"), object(other + "/LINE"), object(other + "/Future App"),
            object(current + "/not-an-app.txt", folder: false),
            object("/Photos"), object("/Files"), object("/Ordinary folder"), object("/Ordinary folder/WeChat")
        ]
        let apps = SyncArchives.apps(in: fixtures, currentDeviceRoot: current)
        let photos = apps.first { $0.directory == "Photos" }!
        let files = apps.first { $0.directory == "Files" }!
        require(photos.archives.map(\.path) == [current + "/Photos", current + "/iOS/Photos", other + "/Photos"],
                "Photos must keep device roots separate and put this device first")
        require(files.archives.map(\.path) == [current + "/Files", current + "/iOS/Files", other + "/Files"],
                "Files must keep folder selections inside their source archive")
        print("PASS: Photos and Files across two device roots")

        require(photos.archives.map(\.isLegacy) == [false, true, false], "Legacy Photos must be labeled")
        require(files.archives.map(\.isLegacy) == [false, true, false], "Legacy Files must be labeled")
        require(!apps.contains { $0.directory == "iOS" }, "The old iOS parent is not a separate app")
        print("PASS: legacy backups grouped with their own source")

        require(apps.map(\.name) == ["Photos", "Files", "WeChat", "Future App", "LINE"],
                "Implemented sources rank before undiscovered app folders")
        require(apps.first { $0.directory == "WeChat" }?.archives.map(\.path) == [other + "/WeChat"],
                "WeChat archives must be discovered like other sources")
        require(apps.first { $0.directory == "LINE" }?.archives.map(\.path) == [other + "/LINE"],
                "Nested folder names must not become apps")
        require(SyncSource.allCases.map(\.rawValue) == ["photos", "files", "wechat"],
                "Only implemented adapters belong in the source registry")
        print("PASS: future apps discovered without enabling adapters")

        require(apps.flatMap(\.archives).allSatisfy { $0.deviceRoot == current || $0.deviceRoot == other },
                "Ordinary drive folders must not become sync archives")
        require(!apps.contains { $0.directory == "not-an-app.txt" }, "A file is not an app directory")
        print("PASS: ordinary folders and files excluded")

        let opaque = "/My backups/Original destination"
        let saved = SyncArchives.apps(in: [object(opaque + "/Photos"), object(opaque + "/Files")], currentDeviceRoot: opaque)
        require(saved.first { $0.directory == "Photos" }?.archives.first?.path == opaque + "/Photos",
                "The saved destination must remain opaque")
        require(saved.first { $0.directory == "Files" }?.archives.first?.path == opaque + "/Files",
                "Files must support the saved destination too")
        print("PASS: opaque saved destination")

        let refreshed = SyncArchives.apps(in: [], currentDeviceRoot: current)
        require(refreshed.allSatisfy { $0.archives.isEmpty }, "A fresh empty listing must not retain old archive paths")
        print("PASS: removed archives do not survive a new listing")
        print("All 7 sync archive checks passed.")
    }
}
