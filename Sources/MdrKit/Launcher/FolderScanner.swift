import Foundation

/// 지금 문서가 있는 폴더와 그 하위 폴더에서 마크다운 파일을 찾습니다(런처 후보).
///
/// 가까운 폴더부터 넓게 훑습니다(너비 우선). 그래서 상한에 걸려 멈추더라도 지금 문서 가까이의 파일은 이미 찾은
/// 뒤입니다. 홈 폴더 바로 아래 문서처럼 큰 폴더에서도 멈추지 않도록 파일 수, 폴더 수, 시간에 상한을 둡니다.
public struct FolderScanner: Sendable {
    public struct Limits: Sendable {
        public var maxFiles: Int
        public var maxDirectories: Int
        public var timeLimit: TimeInterval

        public init(maxFiles: Int = 5000, maxDirectories: Int = 4000, timeLimit: TimeInterval = 1.5) {
            self.maxFiles = maxFiles
            self.maxDirectories = maxDirectories
            self.timeLimit = timeLimit
        }
    }

    public struct Result: Sendable {
        public var root: URL
        /// 찾은 마크다운 파일들(가까운 폴더 먼저)
        public var files: [URL]
        /// 상한에 걸려 다 훑지 못했는지
        public var isTruncated: Bool
        public var elapsed: TimeInterval
    }

    /// 들어가지 않는 폴더 이름입니다. 의존성과 빌드 결과물은 문서가 아니고 크기만 큽니다.
    public static let skippedFolderNames: Set<String> = [
        "node_modules", "build", "Build", "DerivedData", "Pods", "vendor", "target", "dist", "__pycache__", "venv",
    ]

    /// 홈 폴더 바깥에서 들어가지 않는 홈의 하위 폴더입니다. macOS가 접근할 때마다 허락을 묻는 폴더(데스크탑, 문서,
    /// 다운로드, 사진 등)와 Library입니다. 지금 문서가 그 안에 있으면 그 안은 훑습니다(이미 허락받은 곳입니다).
    public static let protectedHomeFolders: Set<String> = [
        "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Applications",
    ]

    public var limits: Limits
    public var home: URL

    public init(limits: Limits = Limits(), home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.limits = limits
        self.home = home.standardizedFileURL
    }

    public func scan(_ root: URL) -> Result {
        let start = Date()
        let root = root.standardizedFileURL
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        var queue: [URL] = [root]
        var head = 0
        var files: [URL] = []
        var truncated = false
        let homePath = home.path

        while head < queue.count {
            if files.count >= limits.maxFiles || head >= limits.maxDirectories
                || Date().timeIntervalSince(start) > limits.timeLimit {
                truncated = true
                break
            }
            let directory = queue[head]
            head += 1
            guard let entries = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { continue }
            var subdirectories: [URL] = []
            for entry in entries.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                let values = try? entry.resourceValues(forKeys: Set(keys))
                // 바로가기 폴더는 따라가지 않습니다(같은 폴더를 돌고 도는 일을 막습니다).
                if values?.isSymbolicLink == true { continue }
                if values?.isDirectory == true {
                    let name = entry.lastPathComponent
                    if values?.isPackage == true || Self.skippedFolderNames.contains(name) { continue }
                    if directory.path == homePath, Self.protectedHomeFolders.contains(name) { continue }
                    subdirectories.append(entry)
                } else if DocumentSource.isMarkdown(fileName: entry.lastPathComponent) {
                    files.append(entry.standardizedFileURL)
                    if files.count >= limits.maxFiles { break }
                }
            }
            queue.append(contentsOf: subdirectories)
        }
        if files.count >= limits.maxFiles { truncated = true }
        return Result(root: root, files: files, isTruncated: truncated, elapsed: Date().timeIntervalSince(start))
    }
}
