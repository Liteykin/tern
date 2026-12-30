import Foundation
import TernCore
import Testing

struct StoreTests {
    @Test func theStateSurvivesARestartAndADamagedFile() throws {
        let folder = try TemporaryFolder(), store = try Store(folder: folder.url)
        var state = store.load()
        for url in ["https://a.com", "https://b.com"] {
            state.openTab(url, in: state.current, select: true)
            try store.save(state)
        }
        let back = store.load()
        #expect(back.spaces == state.spaces && back.items.mapValues(\.kind) == state.items.mapValues(\.kind))
        try store.save(back)
        #expect(store.load() == back)
        try store.save(back)
        try Data("{ half a fi".utf8).write(to: folder.file("state.json"))
        #expect(store.load().items.count == 2, "falls back to the previous save")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).contains { $0.contains("damaged") })
    }

    @Test func aFileFromAnOlderVersionStillLoads() throws {
        let folder = try TemporaryFolder()
        let old = """
            {"version":1,"spaces":[{"id":"S","title":"Work","icon":"star","tint":2,"profile":"default","pinned":["P","F"],"today":["N","gone"],"selected":"gone"}],"current":"S",
             "favorites":{},"items":{
              "P":{"id":"P","name":null,"icon":null,"created":1.5,"active":2.5,"kind":{"type":"tab","url":"https://a.com/x","title":"A","home":"https://a.com/"}},
              "F":{"id":"F","name":"Reading","icon":null,"created":1,"active":1,"kind":{"type":"folder","children":["S1"],"open":true}},
              "S1":{"id":"S1","name":null,"icon":null,"created":1,"active":1,"kind":{"type":"split","children":["X","Y"],"weights":[1,3],"stacked":false}},
              "X":{"id":"X","name":null,"icon":null,"created":1,"active":1,"kind":{"type":"tab","url":"https://x.com","title":"X"}},
              "Y":{"id":"Y","name":null,"icon":null,"created":1,"active":1,"kind":{"type":"tab","url":"https://y.com","title":"Y"}},
              "N":{"id":"N","name":null,"icon":null,"created":1,"active":1,"kind":{"type":"note","title":"Note"}},
              "lost":{"id":"lost","name":null,"icon":null,"created":1,"active":1,"kind":{"type":"tab","url":"https://lost.com","title":""}}},
             "settings":{"archive_after_hours":24,"search_engine":"ddg"}}
            """
        try Data(old.utf8).write(to: folder.file("state.json"))
        let state = try Store(folder: folder.url).load()
        #expect(state.settings.archiveAfterHours == 24 && state.settings.searchEngine == "ddg" && state.settings.blockTrackers)
        #expect(state.items["P"]?.hasDrifted == true && state.items["P"]?.active == .at(2.5))
        #expect(state.items["S1"]?.split?.weights == [0.25, 0.75])
        #expect(state.items["N"]?.note?.board == false)
        #expect(state.items["lost"] == nil && state.spaces[0].selected == nil && state.spaces[0].today == ["N"], "what nothing points to is dropped")
        #expect(state.home(of: "Y") == "S")
    }

    private static let arc = """
        {"version":1,"sidebar":{"containers":[{"global":{}},{
          "topAppsContainerIDs":[{"default":true},"TOP"],
          "spaces":["S1",{"id":"S1","title":"Work","profile":{"default":true},
             "customInfo":{"iconType":{"icon":"star"}},"containerIDs":["unpinned","U","pinned","P"]}],
          "items":[
           "TOP",{"id":"TOP","childrenIds":["F"],"data":{"itemContainer":{}}},
           "P",{"id":"P","childrenIds":["L","E"],"data":{"itemContainer":{}}},
           "U",{"id":"U","childrenIds":["V","MISSING"],"data":{"itemContainer":{}}},
           "F",{"id":"F","childrenIds":[],"createdAt":1,"data":{"tab":{"savedURL":"https://f.com","savedTitle":"F"}}},
           "L",{"id":"L","title":"Reading","childrenIds":["A"],"data":{"list":{}}},
           "A",{"id":"A","childrenIds":[],"data":{"tab":{"savedURL":"https://a.com","savedTitle":"A"}}},
           "E",{"id":"E","childrenIds":[],"data":{"easel":{}}},
           "V",{"id":"V","childrenIds":["X","Y"],"data":{"splitView":{"layoutOrientation":"horizontal"}}},
           "X",{"id":"X","childrenIds":[],"data":{"tab":{"savedURL":"https://x.com"}}},
           "Y",{"id":"Y","childrenIds":[],"data":{"tab":{"savedURL":"https://y.com"}}}
          ]}]}}
        """

    @Test func arcIsImportedOnce() throws {
        var state = BrowserState()
        let arc = Data(Self.arc.utf8)
        let report = try ArcImport(arc).merge(into: &state)
        #expect(report.spaces == 1 && report.tabs == 4 && report.folders == 1 && report.skipped == 1)
        #expect(state.spaces.count == 1)
        #expect(state.spaces[0].pinned == ["L"] && state.spaces[0].today == ["V"])
        #expect(state.favorites["default"] == ["F"])
        #expect(state.items["L"]?.label == "Reading" && state.items["F"]?.created == Date(timeIntervalSinceReferenceDate: 1))
        let before = state
        #expect(try ArcImport(arc).merge(into: &state).spaces == 0)
        #expect(state == before)
        #expect(throws: ArcImport.Failure.self) { try ArcImport(Data("{}".utf8)) }
    }
}
