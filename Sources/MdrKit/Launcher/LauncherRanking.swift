import Foundation

/// 런처 후보의 종류입니다. 같은 문서가 여러 종류에 걸치면 앞의 것(열린 탭)으로 봅니다.
public enum LauncherSourceKind: Int, Comparable, Sendable {
    case openTab = 0
    case recent = 1
    case folder = 2

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// 런처가 검색하는 문서 후보 하나입니다. `ID`는 앱이 정합니다(파일 경로, 창 등).
public struct LauncherEntry<ID: Hashable & Sendable>: Sendable {
    public let id: ID
    public let kind: LauncherSourceKind
    /// 같은 종류 안의 순서입니다. 작을수록 최근입니다.
    public let order: Int
    public let name: String
    /// 이름과 함께 검색하는 경로(폴더 조각을 `/`로 이은 것, 이름 포함)
    public let path: String
    let nameKey: FuzzyMatcher.Key
    let pathKey: FuzzyMatcher.Key

    public init(id: ID, kind: LauncherSourceKind, order: Int, name: String, path: String) {
        self.id = id
        self.kind = kind
        self.order = order
        self.name = name
        self.path = path
        nameKey = FuzzyMatcher.Key(name)
        pathKey = FuzzyMatcher.Key(path)
    }
}

public struct LauncherResult<ID: Hashable & Sendable>: Sendable {
    public let entry: LauncherEntry<ID>
    public let score: Int
    /// 이름에서 맞은 글자 순번(경로로만 맞았으면 비어 있습니다)
    public let namePositions: [Int]
}

public enum LauncherRanking {
    /// 입력에 맞는 후보를 점수 순으로 돌려줍니다.
    ///
    /// 입력이 비어 있으면 열린 탭과 최근 문서만 최근 순으로 보여 줍니다(폴더의 파일은 입력해야 나옵니다).
    /// 이름에 맞으면 경로에만 맞은 것보다 앞에 둡니다. 점수가 비슷하면 열린 탭 → 최근 → 폴더 순입니다.
    public static func rank<ID>(_ entries: [LauncherEntry<ID>], query: String, limit: Int = 200) -> [LauncherResult<ID>] {
        let matcher = FuzzyMatcher(query: query)
        if matcher.query.isEmpty {
            return entries
                .filter { $0.kind != .folder }
                .sorted { ($0.kind, $0.order) < ($1.kind, $1.order) }
                .prefix(limit)
                .map { LauncherResult(entry: $0, score: 0, namePositions: []) }
        }
        var results: [LauncherResult<ID>] = []
        for entry in entries {
            var score: Int
            var positions: [Int] = []
            if let match = matcher.match(entry.nameKey) {
                score = match.score * 2 + 100
                positions = match.positions
            } else if let match = matcher.match(entry.pathKey) {
                score = match.score
            } else {
                continue
            }
            score += [LauncherSourceKind.openTab: 30, .recent: 15, .folder: 0][entry.kind] ?? 0
            results.append(LauncherResult(entry: entry, score: score, namePositions: positions))
        }
        results.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.entry.kind != $1.entry.kind { return $0.entry.kind < $1.entry.kind }
            return $0.entry.order < $1.entry.order
        }
        return Array(results.prefix(limit))
    }

    /// 제목 검색입니다(입력이 `#`으로 시작할 때). `#`을 뗀 입력에 맞는 제목을 점수 순으로, 점수가 같으면
    /// 문서 순서대로 돌려줍니다. `#`만 입력했으면 모든 제목을 문서 순서대로 돌려줍니다.
    /// 돌려주는 값은 제목의 순번과 맞은 글자 순번입니다.
    public static func headings(_ titles: [String], query: String) -> [(index: Int, positions: [Int])] {
        let text = query.drop(while: { $0 == "#" })
        let matcher = FuzzyMatcher(query: String(text))
        let matches = titles.enumerated().compactMap { index, title in
            matcher.match(FuzzyMatcher.Key(title)).map { (index: index, match: $0) }
        }
        return matches
            .sorted { $0.match.score != $1.match.score ? $0.match.score > $1.match.score : $0.index < $1.index }
            .map { ($0.index, $0.match.positions) }
    }
}
