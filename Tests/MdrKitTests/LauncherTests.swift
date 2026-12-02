import Foundation
import Testing
@testable import MdrKit

@Suite("런처 검색")
struct LauncherTests {
    private func match(_ query: String, _ target: String) -> FuzzyMatcher.Match? {
        FuzzyMatcher(query: query).match(FuzzyMatcher.Key(target))
    }

    @Test func 순서대로_들어_있으면_맞음() {
        #expect(match("hdf", "handoff.md") != nil)
        #expect(match("fdh", "handoff.md") == nil)
        #expect(match("HAND", "handoff.md") != nil)
        #expect(match("", "anything")?.score == 0)
    }

    @Test func 한글_조합_중인_입력도_맞음() {
        // 받침 ㄴ 뒤에 홀로 있는 자음 ㄷ: 입력하는 도중의 모습입니다.
        #expect(match("핸ㄷ", "핸드오프.md") != nil)
        // 받침으로 붙은 자음("한")이 다음 글자의 첫소리("하나"의 ㄴ)와 맞습니다.
        #expect(match("한", "하나.md") != nil)
        #expect(match("ㅎㄷㅇㅍ", "핸드오프.md") != nil)
        #expect(match("진행", "docs/progress-진행기록.md") != nil)
        #expect(match("기록진행", "진행기록.md") == nil)
    }

    @Test func 맞은_위치는_원래_글자_순번() {
        let result = match("hof", "handoff.md")
        #expect(result?.positions == [0, 4, 5])
        // 한글 한 글자는 자모 여러 개로 풀리지만 위치는 글자 하나로 셉니다.
        #expect(match("오프", "핸드오프.md")?.positions == [2, 3])
    }

    @Test func 이어진_것과_낱말_첫_글자가_점수가_높음() throws {
        let contiguous = try #require(match("prog", "progress.md"))
        let scattered = try #require(match("prog", "pxrxoxgx.md"))
        #expect(contiguous.score > scattered.score)
        let wordStart = try #require(match("rm", "read-me.md"))
        let middle = try #require(match("rm", "xrxxmx.md"))
        #expect(wordStart.score > middle.score)
    }

    @Test func 같은_이름은_갈릴_때까지_폴더를_늘림() {
        let labels = PathDisambiguator.labels(
            names: ["README.md", "README.md", "notes.md", "README.md"],
            folders: [["src", "a", "docs"], ["src", "b", "docs"], ["src", "a"], ["src", "a"]])
        // README.md 세 개는 한 단계(docs, docs, a)로는 갈리지 않아 두 단계까지 보여 줍니다.
        #expect(labels[0] == ["a", "docs"])
        #expect(labels[1] == ["b", "docs"])
        #expect(labels[3] == ["src", "a"])
        // 이름이 겹치지 않으면 바로 위 폴더 하나만 보여 줍니다.
        #expect(labels[2] == ["a"])
    }

    @Test func 빈_입력은_열린_탭과_최근_문서만_최근_순() {
        let entries = [
            LauncherEntry(id: "f", kind: .folder, order: 0, name: "f.md", path: "f.md"),
            LauncherEntry(id: "r2", kind: .recent, order: 1, name: "r2.md", path: "r2.md"),
            LauncherEntry(id: "t", kind: .openTab, order: 0, name: "t.md", path: "t.md"),
            LauncherEntry(id: "r1", kind: .recent, order: 0, name: "r1.md", path: "r1.md"),
        ]
        #expect(LauncherRanking.rank(entries, query: "").map(\.entry.id) == ["t", "r1", "r2"])
        #expect(LauncherRanking.rank(entries, query: "  ").map(\.entry.id) == ["t", "r1", "r2"])
    }

    @Test func 이름에_맞은_것이_경로에만_맞은_것보다_앞() {
        let entries = [
            LauncherEntry(id: "path", kind: .openTab, order: 0, name: "index.md", path: "design/index.md"),
            LauncherEntry(id: "name", kind: .folder, order: 0, name: "design.md", path: "notes/design.md"),
        ]
        #expect(LauncherRanking.rank(entries, query: "design").map(\.entry.id) == ["name", "path"])
    }

    @Test func 점수가_같으면_열린_탭이_앞() {
        let entries = [
            LauncherEntry(id: "folder", kind: .folder, order: 0, name: "plan.md", path: "plan.md"),
            LauncherEntry(id: "tab", kind: .openTab, order: 3, name: "plan.md", path: "plan.md"),
        ]
        #expect(LauncherRanking.rank(entries, query: "plan").first?.entry.id == "tab")
    }

    @Test func 제목_검색() {
        let titles = ["들어가며", "구조 결정의 이유", "구조", "남은 일"]
        #expect(LauncherRanking.headings(titles, query: "#").map(\.index) == [0, 1, 2, 3])
        let found = LauncherRanking.headings(titles, query: "#구조").map(\.index)
        #expect(Set(found) == [1, 2])
        #expect(found.first == 2)
        #expect(LauncherRanking.headings(titles, query: "## 남은").map(\.index) == [3])
    }

    @Test func 폴더는_가까운_곳부터_훑고_큰_폴더에서_멈춤() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mdr-scan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        func touch(_ path: String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# x".utf8).write(to: url)
        }
        try touch("top.md")
        try touch("a/b/c/deep.md")
        try touch("a/mid.md")
        try touch("node_modules/pkg/readme.md")
        try touch(".hidden/secret.md")
        try touch("a/notes.txt")
        try touch("Some.app/inside.md")

        let all = FolderScanner(home: root.appendingPathComponent("elsewhere")).scan(root)
        #expect(all.files.map(\.lastPathComponent) == ["top.md", "mid.md", "deep.md"])
        #expect(!all.isTruncated)

        let capped = FolderScanner(limits: .init(maxFiles: 2), home: root.appendingPathComponent("elsewhere")).scan(root)
        #expect(capped.files.map(\.lastPathComponent) == ["top.md", "mid.md"])
        #expect(capped.isTruncated)
    }

    @Test func 홈_바로_아래의_허락이_필요한_폴더는_밖에서_들어가지_않음() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mdr-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        for path in ["note.md", "Documents/private.md", "Library/x.md", "src/proj/readme.md"] {
            let url = home.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# x".utf8).write(to: url)
        }
        let scanner = FolderScanner(home: home)
        #expect(scanner.scan(home).files.map(\.lastPathComponent) == ["note.md", "readme.md"])
        // 지금 문서가 Documents 안이면 그 안은 훑습니다.
        #expect(scanner.scan(home.appendingPathComponent("Documents")).files.map(\.lastPathComponent) == ["private.md"])
    }
}
