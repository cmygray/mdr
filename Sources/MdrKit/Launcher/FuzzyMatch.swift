import Foundation

/// 런처(빠른 전환)의 퍼지 검색입니다. 입력의 글자가 대상에 순서대로 들어 있으면 맞은 것으로 봅니다.
///
/// 한글은 자모로 풀어서 비교합니다. 입력하는 도중의 "핸ㄷ"도 "핸드오프"에 맞고, 받침으로 붙어 있는 자음("한")과
/// 다음 글자의 첫소리("하나"의 ㄴ)를 같은 것으로 봅니다. 그래서 글자를 다 조합하기 전에도 결과가 끊기지 않습니다.
public struct FuzzyMatcher: Sendable {
    /// 비교용으로 풀어 둔 글자입니다. 원래 글자 위치(`Character` 순번)를 함께 기억해 맞은 곳을 표시할 때 씁니다.
    public struct Key: Sendable {
        let scalars: [UInt32]
        let origins: [Int]
        /// 각 원래 글자가 낱말의 시작인지(앞 글자가 구분자이거나 소문자→대문자로 바뀌는 곳)
        let wordStarts: [Bool]

        public init(_ text: String) {
            var scalars: [UInt32] = []
            var origins: [Int] = []
            var wordStarts: [Bool] = []
            var previous: Character?
            for (index, character) in text.enumerated() {
                let start: Bool
                if let previous {
                    start = FuzzyMatcher.isSeparator(previous)
                        || (previous.isLowercase && character.isUppercase)
                        || (previous.isLetter != character.isLetter && !FuzzyMatcher.isSeparator(character))
                } else {
                    start = true
                }
                wordStarts.append(start)
                for scalar in FuzzyMatcher.normalize(character) {
                    scalars.append(scalar)
                    origins.append(index)
                }
                previous = character
            }
            self.scalars = scalars
            self.origins = origins
            self.wordStarts = wordStarts
        }

        public var isEmpty: Bool { scalars.isEmpty }
    }

    public struct Match: Equatable, Sendable {
        public var score: Int
        /// 맞은 원래 글자들의 순번(`Character` 기준, 오름차순, 중복 없음)
        public var positions: [Int]
    }

    public let query: Key

    public init(query: String) {
        self.query = Key(query.trimmingCharacters(in: .whitespaces))
    }

    /// 맞으면 점수와 맞은 위치를, 아니면 nil을 돌려줍니다. 빈 입력은 모든 것에 점수 0으로 맞습니다.
    public func match(_ target: Key) -> Match? {
        let q = query.scalars
        let t = target.scalars
        guard !q.isEmpty else { return Match(score: 0, positions: []) }
        guard q.count <= t.count else { return nil }
        // 앞에서부터 처음 맞는 끝을 찾고, 거기서 거꾸로 가며 가장 짧은 구간을 고릅니다(fzf v1과 같은 방식).
        var qi = 0
        var end = -1
        for (ti, scalar) in t.enumerated() where scalar == q[qi] {
            qi += 1
            if qi == q.count { end = ti; break }
        }
        guard end >= 0 else { return nil }
        qi = q.count - 1
        var start = end
        var ti = end
        while ti >= 0 {
            if t[ti] == q[qi] {
                start = ti
                if qi == 0 { break }
                qi -= 1
            }
            ti -= 1
        }
        // 고른 구간 안에서 다시 앞에서부터 맞추며 점수를 매깁니다.
        var score = 0
        var positions: [Int] = []
        var previousMatch = -2
        qi = 0
        for ti in start...end where qi < q.count && t[ti] == q[qi] {
            let origin = target.origins[ti]
            var gain = 16
            if ti == previousMatch + 1 { gain += 24 }          // 이어서 맞음
            let isFirstScalarOfCharacter = ti == 0 || target.origins[ti - 1] != origin
            if isFirstScalarOfCharacter, target.wordStarts[origin] { gain += 20 }  // 낱말 첫 글자
            if ti == 0 { gain += 12 }                            // 맨 앞
            score += gain
            if positions.last != origin { positions.append(origin) }
            previousMatch = ti
            qi += 1
        }
        // 구간 안의 맞지 않은 글자와, 대상이 긴 것에 작은 벌점을 줍니다.
        score -= (end - start + 1 - q.count) * 2
        score -= t.count / 8
        return Match(score: score, positions: positions)
    }

    static func isSeparator(_ character: Character) -> Bool {
        character == " " || character == "-" || character == "_" || character == "." || character == "/" || character == "#"
    }

    // MARK: Normalize

    /// 비교용 스칼라들입니다. 소문자로 바꾸고, 한글은 첫소리·가운뎃소리 자모로 풉니다(받침은 첫소리로 바꿉니다).
    static func normalize(_ character: Character) -> [UInt32] {
        var result: [UInt32] = []
        for scalar in character.unicodeScalars {
            let value = scalar.value
            switch value {
            case 0xAC00...0xD7A3:
                // 완성형 한글 음절
                let offset = value - 0xAC00
                result.append(0x1100 + offset / (21 * 28))
                result.append(0x1161 + (offset % (21 * 28)) / 28)
                let final = offset % 28
                if final > 0 { result.append(contentsOf: finalToInitials[Int(final) - 1]) }
            case 0x1100...0x1112:
                result.append(value)
            case 0x1161...0x1175:
                result.append(value)
            case 0x11A8...0x11C2:
                result.append(contentsOf: finalToInitials[Int(value - 0x11A8)])
            case 0x3131...0x314E:
                // 호환용 자음(입력 중에 홀로 있는 자음)
                result.append(contentsOf: compatibilityConsonants[Int(value - 0x3131)])
            case 0x314F...0x3163:
                result.append(0x1161 + (value - 0x314F))
            default:
                for lowered in String(scalar).lowercased().unicodeScalars {
                    result.append(lowered.value)
                }
            }
        }
        return result
    }

    private static func initials(_ indices: [UInt32]) -> [UInt32] { indices.map { 0x1100 + $0 } }

    /// 받침 27개(ㄱ ㄲ ㄳ ㄴ ㄵ ㄶ ㄷ ㄹ ㄺ ㄻ ㄼ ㄽ ㄾ ㄿ ㅀ ㅁ ㅂ ㅄ ㅅ ㅆ ㅇ ㅈ ㅊ ㅋ ㅌ ㅍ ㅎ)를 첫소리로
    private static let finalToInitials: [[UInt32]] = [
        [0], [1], [0, 9], [2], [2, 12], [2, 18], [3], [5], [5, 0], [5, 6], [5, 7], [5, 9], [5, 16], [5, 17], [5, 18],
        [6], [7], [7, 9], [9], [10], [11], [12], [14], [15], [16], [17], [18],
    ].map(initials)

    /// 호환용 자음 30개(ㄱ ㄲ ㄳ ㄴ ㄵ ㄶ ㄷ ㄸ ㄹ ㄺ ㄻ ㄼ ㄽ ㄾ ㄿ ㅀ ㅁ ㅂ ㅃ ㅄ ㅅ ㅆ ㅇ ㅈ ㅉ ㅊ ㅋ ㅌ ㅍ ㅎ)를 첫소리로
    private static let compatibilityConsonants: [[UInt32]] = [
        [0], [1], [0, 9], [2], [2, 12], [2, 18], [3], [4], [5], [5, 0], [5, 6], [5, 7], [5, 9], [5, 16], [5, 17], [5, 18],
        [6], [7], [8], [7, 9], [9], [10], [11], [12], [13], [14], [15], [16], [17], [18],
    ].map(initials)
}

/// 같은 이름의 파일들을 가를 수 있을 만큼만 폴더 경로를 보여 줍니다.
public enum PathDisambiguator {
    /// `folders`는 파일마다 그 파일이 든 폴더의 경로 조각들(바깥→안)입니다. 돌려주는 값은 파일마다 보여 줄
    /// 폴더 조각들입니다. 이름이 겹치지 않는 파일은 바로 위 폴더 하나, 겹치면 서로 갈릴 때까지 위로 늘립니다.
    public static func labels(names: [String], folders: [[String]]) -> [[String]] {
        precondition(names.count == folders.count)
        var result = folders.map { Array($0.suffix(1)) }
        let groups = Dictionary(grouping: names.indices, by: { names[$0].lowercased() })
        for (_, members) in groups where members.count > 1 {
            let deepest = members.map { folders[$0].count }.max() ?? 0
            var depth = 1
            while depth <= deepest {
                let suffixes = members.map { folders[$0].suffix(depth).joined(separator: "/") }
                if Set(suffixes).count == suffixes.count { break }
                depth += 1
            }
            for member in members {
                result[member] = Array(folders[member].suffix(depth))
            }
        }
        return result
    }
}
