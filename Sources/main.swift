// Reposlet：Git のリポジトリになっているフォルダに Finder の「Git」タグを付け、
// Git の管理から外れたフォルダからは外すアプリ。
//
// - `--run [--dry-run] [--quiet]` で起動されたとき（launchd から）：画面を出さずに同期する。
//   ログに書く行は標準出力（launchd のログ）に出し、結果を last-run.json に保存する。
//   launchd から zsh などを直接起動するとフルディスクアクセスが効かないが、このアプリが自分で探索すれば、
//   アプリに与えた許可で読める。
// - `--untag フォルダ [--dry-run]`：そのフォルダと中の「Git」タグを外す（uninstall.sh が使う）。
// - 引数なしで開いたとき（Finder などから）：前回の結果、タグ付きのフォルダ、除外するフォルダ、リポジトリを画面に出す。
//
// 除外先は ~/Library/Application Support/Reposlet/excludes.txt。実行時刻とログの場所は launchd の plist から読む。
import AppKit
import CoreServices
import SwiftUI

let jobLabel = "local.reposlet"
let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
let jobPlistURL = home.appendingPathComponent("Library/LaunchAgents/\(jobLabel).plist")
let appSupportURL = home.appendingPathComponent("Library/Application Support/Reposlet")
let stateURL = appSupportURL.appendingPathComponent("last-run.json")
/// 除外先の一覧（1行に1フォルダ）。画面からも編集する
let excludesURL = appSupportURL.appendingPathComponent("excludes.txt")
let searchFolderSettings = SearchFolderSettings(url: appSupportURL.appendingPathComponent("search-folders.json"),
                                                 home: home.path)
let tagName = "Git"

/// アプリにある言語（正本は英語）
let supportedLanguages = ["en", "ja"]
/// 言語の設定を保存するキー（このアプリの UserDefaults。空なら macOS の設定に合わせる）
let languageDefaultsKey = "Language"

/// 画面の言語。アプリで選んだ言語があればそれ、なければ macOS の言語設定とアプリにある訳から決める。
var uiLanguage: String {
  if let chosen = UserDefaults.standard.string(forKey: languageDefaultsKey), supportedLanguages.contains(chosen) {
    return chosen
  }
  return Bundle.main.preferredLocalizations.first ?? "en"
}
var uiLocale: Locale { Locale(identifier: uiLanguage) }

/// 言語ごとの訳の入った Bundle（en.lproj などのフォルダ）。見つからなければ本体。
private var languageBundles: [String: Bundle] = [:]
func languageBundle(_ language: String) -> Bundle {
  if let cached = languageBundles[language] { return cached }
  let bundle = Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? Bundle.main
  languageBundles[language] = bundle
  return bundle
}

/// 画面などに出す文を引く。正本は英語で、訳は Resources/<言語>.lproj/Localizable.strings にある
/// （訳の漏れは tools/check-strings.py で調べる）。埋め込みは %@・%d（順番を変えるときは %1$@ など）。
func L(_ key: String, _ args: CVarArg...) -> String {
  let format = languageBundle(uiLanguage).localizedString(forKey: key, value: key, table: nil)
  return args.isEmpty ? format : String(format: format, locale: uiLocale, arguments: args)
}

/// 1回の実行の結果。
struct RunRecord: Codable {
  var start: Date
  var end: Date
  var exitCode: Int32
  var dryRun: Bool
  var keep: Int
  var added: [String]
  var removed: [String]
  var warnings: [String]
  /// この回のログ（そのまま）
  var log: String
  /// 読めない場所があったか（フルディスクアクセスの案内を出す）。0.3.0 以前の記録にはない
  var permissionProblem: Bool?
}

/// 自動で同期する時刻の決め方
enum ScheduleMode: String, CaseIterable, Identifiable {
  case daily, interval, off
  var id: String { rawValue }
  var title: String {
    switch self {
    case .daily: return L("Every day")
    case .interval: return L("Every few hours")
    case .off: return L("Never")
    }
  }
}

/// 「一定の間隔」で選べる時間（24 を割り切れるもの）
let intervalChoices = [1, 2, 3, 4, 6, 8, 12]

/// launchd の plist の中身のうち、画面で扱うもの（実行する時刻・ログイン時の実行・ログの場所）。
/// 正本は plist そのもの。「N時間ごと」は、スリープ中に時刻を過ぎたときも起きたときに実行されるよう、
/// StartInterval（秒ごと）ではなく、時刻を並べた StartCalendarInterval で表す。
struct JobSettings: Equatable {
  var exists = false
  var mode: ScheduleMode = .daily
  /// 毎日：その時刻。一定の間隔：起点の時刻
  var hour = 10
  var minute = 0
  var intervalHours = 6
  var runAtLoad = false
  var logPath: String?
  /// plist にある時刻の指定そのまま（次回の計算に使う）
  var entries: [[String: Int]] = []

  /// 保存するときに StartCalendarInterval に入れる時刻（時・分）
  var plannedTimes: [(hour: Int, minute: Int)] {
    switch mode {
    case .off: return []
    case .daily: return [(hour, minute)]
    case .interval:
      return stride(from: 0, to: 24, by: intervalHours).map { ((hour + $0) % 24, minute) }.sorted { $0.hour < $1.hour }
    }
  }

  static func == (a: JobSettings, b: JobSettings) -> Bool {
    a.exists == b.exists && a.mode == b.mode && a.hour == b.hour && a.minute == b.minute
      && a.intervalHours == b.intervalHours && a.runAtLoad == b.runAtLoad && a.logPath == b.logPath && a.entries == b.entries
  }

  static func load() -> JobSettings {
    guard let data = try? Data(contentsOf: jobPlistURL),
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else { return JobSettings() }
    var s = JobSettings(exists: true)
    s.logPath = plist["StandardOutPath"] as? String
    s.runAtLoad = plist["RunAtLoad"] as? Bool ?? false
    if let one = plist["StartCalendarInterval"] as? [String: Int] { s.entries = [one] }
    if let many = plist["StartCalendarInterval"] as? [[String: Int]] { s.entries = many }
    let times = s.entries.compactMap { e -> (Int, Int)? in
      guard let h = e["Hour"], e.keys.allSatisfy({ $0 == "Hour" || $0 == "Minute" }) else { return nil }
      return (h, e["Minute"] ?? 0)
    }.sorted { $0.0 < $1.0 }
    if s.entries.isEmpty {
      s.mode = .off
    } else if times.count == 1 {
      (s.mode, s.hour, s.minute) = (.daily, times[0].0, times[0].1)
    } else if times.count == s.entries.count, 24 % times.count == 0,
              Set(times.map(\.1)).count == 1,
              zip(times, times.dropFirst()).allSatisfy({ $1.0 - $0.0 == 24 / times.count }) {
      (s.mode, s.intervalHours, s.hour, s.minute) = (.interval, 24 / times.count, times[0].0, times[0].1)
    } else if let first = times.first {
      // 手で書いた独自の時刻。画面では「毎日」の最初の時刻として見せる（保存すると置き換わる）
      (s.mode, s.hour, s.minute) = (.daily, first.0, first.1)
    }
    return s
  }

  /// 次に実行される日時（plist にある時刻の指定から計算する）
  func nextRun(after now: Date = Date()) -> Date? {
    entries.compactMap { e -> Date? in
      var c = DateComponents()
      c.month = e["Month"]; c.day = e["Day"]; c.weekday = e["Weekday"].map { $0 % 7 + 1 }
      c.hour = e["Hour"]; c.minute = e["Minute"] ?? 0
      return Calendar.current.nextDate(after: now, matching: c, matchingPolicy: .nextTime)
    }.min()
  }

  /// 画面に出す説明（例：「毎日 10:00」「6時間ごと（4:00・10:00・16:00・22:00）」）
  var summary: String {
    func t(_ h: Int, _ m: Int) -> String { String(format: "%d:%02d", h, m) }
    switch mode {
    case .off: return L("No automatic sync")
    case .daily: return L("Every day at %@", t(hour, minute))
    case .interval:
      let times = plannedTimes
      if times.count <= 6 {
        return L("Every %1$d hours (%2$@)", intervalHours, times.map { t($0.hour, $0.minute) }.joined(separator: L(", ")))
      }
      return intervalHours == 1 ? L("Every hour from %@", t(hour, minute))
        : L("Every %1$d hours from %2$@", intervalHours, t(hour, minute))
    }
  }

  /// 「N時間ごと」の選択肢の名前
  static func intervalTitle(_ hours: Int) -> String {
    hours == 1 ? L("Every hour") : L("Every %d hours", hours)
  }

  /// plist を書き換える（ほかの項目はそのまま残す）
  func write() throws {
    let data = try Data(contentsOf: jobPlistURL)
    guard var plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
      throw NSError(domain: "Reposlet", code: 1, userInfo: [NSLocalizedDescriptionKey: L("Cannot read the launchd configuration file.")])
    }
    let times = plannedTimes.map { ["Hour": $0.hour, "Minute": $0.minute] }
    switch mode {
    case .off: plist.removeValue(forKey: "StartCalendarInterval")
    case .daily: plist["StartCalendarInterval"] = times[0]
    case .interval: plist["StartCalendarInterval"] = times
    }
    plist["RunAtLoad"] = runAtLoad
    let out = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try out.write(to: jobPlistURL, options: .atomic)
  }
}

// MARK: - 同期の本体

/// 終了コードを返す処理の出力先（launchd から動くときは標準出力＝ログ）
func writeOut(_ text: String) {
  FileHandle.standardOutput.write(text.data(using: .utf8)!)
}

func stamp(_ date: Date) -> String {
  let f = DateFormatter()
  f.locale = Locale(identifier: "en_US_POSIX")
  f.dateFormat = "yyyy-MM-dd HH:mm:ss"
  return f.string(from: date)
}

/// 除外先の一覧を読む。ファイルがなければ、アプリに同梱した例（excludes.example.txt）から作る。
func loadExcludeList() -> [String] {
  ensureExcludesFile()
  let text = (try? String(contentsOf: excludesURL, encoding: .utf8)) ?? ""
  return text.components(separatedBy: "\n").compactMap(excludePath(fromLine:))
}

func ensureExcludesFile() {
  let fm = FileManager.default
  guard !fm.fileExists(atPath: excludesURL.path) else { return }
  try? fm.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
  if let example = Bundle.main.url(forResource: "excludes.example", withExtension: "txt") {
    try? fm.copyItem(at: example, to: excludesURL)
  } else {
    try? "~/Library\n".write(to: excludesURL, atomically: true, encoding: .utf8)
  }
}

/// excludes.txt の1行を絶対パスにする（空行・コメント・/ か ~ で始まらない行は nil）
func excludePath(fromLine raw: String) -> String? {
  let line = raw.trimmingCharacters(in: .whitespaces)
  guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
  var path = line
  if path == "~" || path.hasPrefix("~/") { path = home.path + path.dropFirst() }
  guard path.hasPrefix("/") else { return nil }
  return URL(fileURLWithPath: path).standardizedFileURL.path
}

/// 「Git」タグが付いているか。URL は値を覚えてしまうので、毎回作り直す
func hasTag(_ path: String) -> Bool {
  let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.tagNamesKey])
  return values?.tagNames?.contains(tagName) ?? false
}

/// 「Git」タグを付ける・外す。ほかのタグはそのまま残す
func setTag(_ path: String, _ on: Bool) throws {
  let url = URL(fileURLWithPath: path)
  var names = try url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
  if on {
    guard !names.contains(tagName) else { return }
    names.append(tagName)
  } else {
    guard names.contains(tagName) else { return }
    names.removeAll { $0 == tagName }
  }
  try (url as NSURL).setResourceValue(names, forKey: .tagNamesKey)
}

/// Spotlight で「Git」タグが付いているものを、指定したフォルダの中から探す。
/// Spotlight の API（MDQuery）に直接問い合わせ、結果がそろうまで待つ。失敗したら nil（そのときは何も変えずに止める）
func taggedPaths(in folders: [String]) -> [String]? {
  guard !folders.isEmpty else { return [] }
  let queryString = "kMDItemUserTags == \"\(tagName)\"" as CFString
  guard let query = MDQueryCreate(kCFAllocatorDefault, queryString, nil, nil) else { return nil }
  MDQuerySetSearchScope(query, folders as CFArray, 0)
  guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return nil }
  var paths: [String] = []
  for index in 0..<MDQueryGetResultCount(query) {
    guard let raw = MDQueryGetResultAtIndex(query, index) else { continue }
    let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
    guard let itemPath = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
    let path = URL(fileURLWithPath: itemPath).standardizedFileURL.path
    if folders.contains(where: { isInside(path, $0) }) { paths.append(path) }
  }
  return paths
}

/// ログのファイルに書き足す（launchd から動くときは標準出力がログになるので、画面から同期したときに使う）
func appendToLog(_ text: String, at path: String) {
  let url = URL(fileURLWithPath: path)
  try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  if !FileManager.default.fileExists(atPath: path) {
    FileManager.default.createFile(atPath: path, contents: nil)
  }
  guard let handle = try? FileHandle(forWritingTo: url) else { return }
  defer { try? handle.close() }
  _ = try? handle.seekToEnd()
  try? handle.write(contentsOf: Data(text.utf8))
}

/// ログの場所（launchd の plist にあればそれ）
func logPath(_ settings: JobSettings) -> String {
  settings.logPath ?? home.appendingPathComponent("Library/Logs/reposlet.log").path
}

/// 同期する。タグを付け・外し、ログに書く行を out に渡し、結果を返す
func performSync(dryRun: Bool, quiet: Bool, out: (String) -> Void) -> RunRecord {
  let start = Date()
  var record = RunRecord(start: start, end: start, exitCode: 0, dryRun: dryRun, keep: 0,
                         added: [], removed: [], warnings: [], log: "", permissionProblem: false)
  var log = ""
  func emit(_ line: String) { log += line + "\n"; out(line) }
  func warn(_ line: String) { record.warnings.append(line); emit("WARNING: " + line) }

  let preferences: RepositorySearchPreferences
  do {
    preferences = try searchFolderSettings.load()
  } catch {
    emit("ERROR: " + L("Could not read the search folders: %@", error.localizedDescription))
    record.exitCode = 1; record.end = Date(); record.log = log
    return record
  }
  let scope = RepositorySearchScope(roots: preferences.folders, excludes: loadExcludeList(), home: home.path,
                                    excludesHiddenFolders: preferences.excludesHiddenFolders)
  let scan = findRepositories(in: scope)
  if !scan.unreadable.isEmpty {
    warn(L("Some folders could not be searched. The folders that could be checked are synced, but the sync is incomplete."))
    for item in scan.unreadable { warn(L("Could not read: %@", item.path)) }
    record.permissionProblem = scan.unreadable.contains { $0.permission }
  }
  // 外す候補を先に調べる。調べられなければ、何も変えずに止める
  guard let tagged = taggedPaths(in: scope.roots) else {
    emit("ERROR: " + L("Could not search for tagged folders with Spotlight. Nothing was changed."))
    record.exitCode = 1; record.end = Date(); record.log = log
    return record
  }

  for repo in scan.repos {
    if hasTag(repo) {
      record.keep += 1
      if !quiet { emit("KEEP  : \(repo)") }
      continue
    }
    do {
      if !dryRun { try setTag(repo, true) }
      record.added.append(repo)
      emit("ADD   : \(repo)")
    } catch {
      warn(L("Could not add the tag to %1$@: %2$@", repo, error.localizedDescription))
    }
  }

  let fm = FileManager.default
  for path in tagged where scope.includes(path) {
    var isDir: ObjCBool = false
    let attributes = try? fm.attributesOfItem(atPath: path)
    guard attributes?[.type] as? FileAttributeType != .typeSymbolicLink,
          fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
          fm.isReadableFile(atPath: path), fm.isExecutableFile(atPath: path) else { continue }
    // Spotlight の結果に頼らず、今 .git がないことを確かめ直す（壊れたリンクの .git もあるとみなす）
    let gitPath = path + "/.git"
    guard (try? fm.attributesOfItem(atPath: gitPath)) == nil, hasTag(path) else { continue }
    do {
      if !dryRun { try setTag(path, false) }
      record.removed.append(path)
      emit("REMOVE: \(path)")
    } catch {
      warn(L("Could not remove the tag from %1$@: %2$@", path, error.localizedDescription))
    }
  }

  if dryRun { emit("DRY RUN: " + L("no tags were changed.")) }
  emit("SUMMARY -> KEEP: \(record.keep), ADD: \(record.added.count), REMOVE: \(record.removed.count)")
  // 探しきれなかったときは、成功扱いにしない
  record.exitCode = scan.unreadable.isEmpty ? 0 : 1
  record.end = Date()
  record.log = log
  return record
}

/// そのフォルダ自身と、その中で「Git」タグが付いているものからタグを外す。外した数を返す
func untagAll(in folder: String, allowedRoots: [String] = [home.path],
              dryRun: Bool = false, out: (String) -> Void = { _ in }) -> Result<Int, Error> {
  let target = URL(fileURLWithPath: folder).standardizedFileURL.path
  var isDir: ObjCBool = false
  guard allowedRoots.contains(where: { isInside(target, $0) }) else {
    return .failure(NSError(domain: "Reposlet", code: 2, userInfo: [NSLocalizedDescriptionKey:
      L("Specify your home folder or a folder inside it: %@", folder)]))
  }
  guard FileManager.default.fileExists(atPath: target, isDirectory: &isDir), isDir.boolValue else {
    return .failure(NSError(domain: "Reposlet", code: 2, userInfo: [NSLocalizedDescriptionKey:
      L("Could not read: %@", folder)]))
  }
  guard let tagged = taggedPaths(in: [target]) else {
    return .failure(NSError(domain: "Reposlet", code: 3, userInfo: [NSLocalizedDescriptionKey:
      L("Could not search for tagged folders with Spotlight. Nothing was changed.")]))
  }
  var count = 0
  for path in [target] + tagged where isInside(path, target) && hasTag(path) {
    if !dryRun {
      do { try setTag(path, false) } catch { return .failure(error) }
    }
    out("UNTAG : \(path)")
    count += 1
  }
  if dryRun { out("DRY RUN: " + L("no tags were changed.")) }
  out("SUMMARY -> UNTAG: \(count)")
  return .success(count)
}

func saveRecord(_ record: RunRecord) {
  do {
    try FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted]
    try encoder.encode(record).write(to: stateURL, options: .atomic)
  } catch {
    FileHandle.standardError.write((L("WARNING: Cannot save the result: %@", "\(error)") + "\n").data(using: .utf8)!)
  }
}

// MARK: - 画面を出さずに動くとき（launchd から・uninstall.sh から）

/// --run [--dry-run] [--quiet]：同期してログに書き、結果を保存する
func runFromCommandLine(_ args: [String]) -> Int32 {
  let start = Date()
  writeOut(L("=== %1$@ started %2$@", stamp(start), args.joined(separator: " ")) + "\n")
  let record = performSync(dryRun: args.contains("--dry-run"), quiet: args.contains("--quiet")) { writeOut($0 + "\n") }
  writeOut(L("=== %1$@ finished (exit code %2$d)", stamp(Date()), Int(record.exitCode)) + "\n")
  saveRecord(record)
  return record.exitCode
}

/// --untag フォルダ [--dry-run]：そのフォルダと中の「Git」タグを外す
func untagFromCommandLine(_ args: [String]) -> Int32 {
  guard let folder = args.first(where: { !$0.hasPrefix("--") }) else {
    FileHandle.standardError.write((L("--untag needs a folder.") + "\n").data(using: .utf8)!)
    return 2
  }
  switch untagAll(in: folder, dryRun: args.contains("--dry-run"), out: { writeOut($0 + "\n") }) {
  case .success: return 0
  case .failure(let error):
    FileHandle.standardError.write(("ERROR: " + error.localizedDescription + "\n").data(using: .utf8)!)
    return 1
  }
}

// MARK: - 画面（Finder などから開いたとき）

/// コマンドを実行して、終了コードと標準出力を返す。
func runCommand(_ path: String, _ args: [String], environment: [String: String]? = nil) -> (status: Int32, output: String) {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: path)
  process.arguments = args
  if let environment { process.environment = environment }
  let pipe = Pipe()
  process.standardOutput = pipe
  process.standardError = pipe
  do {
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
  } catch {
    return (-1, "\(error)")
  }
}

@MainActor
final class Model: ObservableObject {
  let repositories = RepositoryInventory()
  @Published var repositoryNavigation: RepositoryNavigation?
  @Published var record: RunRecord?
  @Published var settings = JobSettings.load()
  @Published var syncing = false
  @Published var busy = false
  @Published var message: String?
  @Published var excludes: [String] = []
  @Published private var searchPreferences = RepositorySearchPreferences(folders: [home.path])
  /// アプリで選んだ言語（空なら macOS の設定に合わせる）。変えると画面がその場で描き直される
  @Published var language = UserDefaults.standard.string(forKey: languageDefaultsKey) ?? "" {
    didSet {
      if language.isEmpty {
        UserDefaults.standard.removeObject(forKey: languageDefaultsKey)
      } else {
        UserDefaults.standard.set(language, forKey: languageDefaultsKey)
      }
      onLanguageChange?()
    }
  }
  @Published var settingsPage: SettingsPage = .general
  var canSearchChangedFiles = false
  var openSettings: (SettingsPage?) -> Void = { _ in }
  var onLanguageChange: (() -> Void)?

  init() { load() }

  func load() {
    settings = JobSettings.load()
    excludes = loadExcludeList()
    do {
      searchPreferences = try searchFolderSettings.load()
    } catch {
      searchPreferences = RepositorySearchPreferences(folders: [])
      message = L("Could not read the search folders: %@", error.localizedDescription)
    }
    repositories.updateScope(searchScope)
    guard let data = try? Data(contentsOf: stateURL) else { record = nil; return }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    record = try? decoder.decode(RunRecord.self, from: data)
  }

  private func loadExcludes() {
    excludes = loadExcludeList()
    repositories.updateScope(searchScope)
  }

  var searchFolders: [String] { searchPreferences.folders }
  var excludesHiddenFolders: Bool { searchPreferences.excludesHiddenFolders }

  var searchScope: RepositorySearchScope {
    RepositorySearchScope(roots: searchFolders, excludes: excludes, home: home.path,
                          excludesHiddenFolders: excludesHiddenFolders)
  }

  private func updateSearchPreferences(adding: Bool = false, _ update: (inout RepositorySearchPreferences) -> Void) {
    do {
      let current = try adding ? searchFolderSettings.loadForAddingFolders() : searchFolderSettings.load()
      var updated = current
      update(&updated)
      if updated != current { try searchFolderSettings.save(updated) }
      searchPreferences = updated
      repositories.updateScope(searchScope)
      message = nil
    } catch {
      message = L("Could not update the search settings: %@", error.localizedDescription)
    }
  }

  func chooseSearchFolders() {
    chooseFolders(prompt: L("Add"), message: L("Choose folders to search for Git repositories.")) { [weak self] urls in
      self?.addSearchFolders(urls)
    }
  }

  private func addSearchFolders(_ urls: [URL]) {
    let folders = urls.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
    let visibleFolders = folders.filter { !isGitMetadataPath($0) && (!excludesHiddenFolders || !isHiddenSearchPath($0)) }
    if !visibleFolders.isEmpty {
      updateSearchPreferences(adding: true) { preferences in
        var seen = Set(preferences.folders)
        preferences.folders += visibleFolders.filter { seen.insert($0).inserted }
      }
    }
    if visibleFolders.count < folders.count && message == nil {
      message = folders.contains(where: isGitMetadataPath)
        ? L("Git metadata folders are always excluded.")
        : L("Folders whose names start with “.” are currently excluded.")
    }
  }

  func removeSearchFolder(_ path: String) {
    updateSearchPreferences { $0.folders.removeAll { $0 == path } }
  }

  func setExcludesHiddenFolders(_ enabled: Bool) {
    updateSearchPreferences { $0.excludesHiddenFolders = enabled }
  }

  /// 除外できるか。できなければ理由を返す。
  func exclusionProblem(_ path: String) -> String? {
    if path == home.path || path == "/" || !([home.path] + searchFolders).contains(where: { isInside(path, $0) }) {
      return L("Choose a folder inside your home folder or within the search scope.")
    }
    if isGitMetadataPath(path) { return L("Git metadata folders are always excluded.") }
    if excludesHiddenFolders && isHiddenSearchPath(path) { return L("Folders whose names start with “.” are currently excluded.") }
    if let base = excludes.first(where: { isInside(path, $0) }) {
      return L("Already excluded (%@).", shortPath(base))
    }
    return nil
  }

  /// 除外に追加し、そのフォルダと中の「Git」タグを外す。
  func addExclusion(_ rawPath: String) {
    let path = URL(fileURLWithPath: rawPath).standardizedFileURL.path
    if let problem = exclusionProblem(path) { message = problem; return }
    ensureExcludesFile()
    var text = (try? String(contentsOf: excludesURL, encoding: .utf8)) ?? ""
    if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
    text += shortPath(path) + "\n"
    do {
      try text.write(to: excludesURL, atomically: true, encoding: .utf8)
    } catch {
      message = L("Could not write excludes.txt: %@", error.localizedDescription)
      return
    }
    loadExcludes()
    busy = true
    message = L("Removing tags inside %@…", shortPath(path))
    let allowedRoots = [home.path] + searchFolders
    DispatchQueue.global().async {
      let result = untagAll(in: path, allowedRoots: allowedRoots)
      DispatchQueue.main.async {
        self.busy = false
        switch result {
        case .success(let count):
          self.message = L("Excluded %1$@ and removed %2$@ “Git” tags.", shortPath(path), "\(count)")
        case .failure(let error):
          self.message = L("Excluded the folder, but could not remove the tags: %@", error.localizedDescription)
        }
      }
    }
  }

  /// 除外から外す。excludes.txt の、その行だけを消す（コメントなどは残す）。
  func removeExclusion(_ path: String) {
    let text = (try? String(contentsOf: excludesURL, encoding: .utf8)) ?? ""
    let kept = text.components(separatedBy: "\n").filter { excludePath(fromLine: $0) != path }
    do {
      try kept.joined(separator: "\n").write(to: excludesURL, atomically: true, encoding: .utf8)
    } catch {
      message = L("Could not write excludes.txt: %@", error.localizedDescription)
      return
    }
    loadExcludes()
    message = L("Stopped excluding %@.", shortPath(path))
  }

  func chooseExclusions() {
    chooseFolders(prompt: L("Exclude"),
                  message: L("Choose folders to exclude. The “Git” tag is removed from them and from everything inside.")) { [weak self] urls in
      for url in urls { self?.addExclusion(url.path) }
    }
  }

  private func chooseFolders(prompt: String, message: String, onChoose: @escaping ([URL]) -> Void) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = true
    panel.showsHiddenFiles = !excludesHiddenFolders
    panel.directoryURL = home
    panel.prompt = prompt
    panel.message = message
    let complete: (NSApplication.ModalResponse) -> Void = { response in
      if response == .OK { onChoose(panel.urls) }
    }
    if let window = NSApp.keyWindow {
      panel.beginSheetModal(for: window, completionHandler: complete)
    } else {
      panel.begin(completionHandler: complete)
    }
  }

  /// このアプリの中で今すぐ同期する。自動の同期と同じ形でログに書き足し、結果を保存する
  func syncNow() {
    message = nil
    syncing = true
    let log = logPath(settings)
    DispatchQueue.global(qos: .userInitiated).async {
      var text = L("=== %1$@ started %2$@", stamp(Date()), L("Sync Now")) + "\n"
      let record = performSync(dryRun: false, quiet: true) { text += $0 + "\n" }
      text += L("=== %1$@ finished (exit code %2$d)", stamp(Date()), Int(record.exitCode)) + "\n"
      appendToLog(text, at: log)
      saveRecord(record)
      DispatchQueue.main.async {
        self.syncing = false
        self.load()
      }
    }
  }

  /// 自動で同期する時刻の設定を保存し、launchd に読み込み直させる。
  func applySchedule(_ new: JobSettings) {
    let domain = "gui/\(getuid())"
    if runCommand("/bin/launchctl", ["print", "\(domain)/\(jobLabel)"]).output.contains("state = running") {
      message = L("A sync is running. Save again after it finishes.")
      return
    }
    busy = true
    message = L("Saving the schedule…")
    DispatchQueue.global().async {
      var problem: String?
      do {
        try new.write()
        _ = runCommand("/bin/launchctl", ["bootout", "\(domain)/\(jobLabel)"])
        for _ in 0..<20 {
          if runCommand("/bin/launchctl", ["print", "\(domain)/\(jobLabel)"]).status != 0 { break }
          Thread.sleep(forTimeInterval: 0.5)
        }
        let boot = runCommand("/bin/launchctl", ["bootstrap", domain, jobPlistURL.path])
        if boot.status != 0 {
          problem = L("Could not load the job into launchd: %@", boot.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
      } catch {
        problem = L("Could not save: %@", error.localizedDescription)
      }
      DispatchQueue.main.async {
        self.busy = false
        self.settings = JobSettings.load()
        let s = self.settings
        let done: String
        switch (s.mode == .off, s.runAtLoad) {
        case (true, false): done = L("Automatic sync is now off.")
        case (true, true): done = L("Automatic sync is now off. It still syncs at login.")
        case (false, false): done = L("Automatic sync: %@.", s.summary)
        case (false, true): done = L("Automatic sync: %@. Also syncs at login.", s.summary)
        }
        self.message = problem ?? done
      }
    }
  }

  func openFullLog() {
    let path = logPath(settings)
    NSWorkspace.shared.open([URL(fileURLWithPath: path)],
                            withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
                            configuration: NSWorkspace.OpenConfiguration())
  }
}

func displayDate(_ date: Date) -> String {
  let cal = Calendar.current
  let clock = DateFormatter()
  clock.dateFormat = "H:mm"
  let time = clock.string(from: date)
  if cal.isDateInToday(date) { return L("Today %@", time) }
  if cal.isDateInYesterday(date) { return L("Yesterday %@", time) }
  if cal.isDateInTomorrow(date) { return L("Tomorrow %@", time) }
  let day = DateFormatter()
  day.locale = uiLocale
  day.setLocalizedDateFormatFromTemplate("MMMdEEE")
  return "\(day.string(from: date)) \(time)"
}

func shortPath(_ path: String) -> String {
  let h = home.path
  if path == h { return "~" }
  return path.hasPrefix(h + "/") ? "~" + path.dropFirst(h.count) : path
}

func revealInFinder(_ path: String) {
  NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

struct StatView: View {
  let title: String
  let value: Int
  let symbol: String
  let color: Color

  var body: some View {
    VStack(spacing: 4) {
      Image(systemName: symbol).font(.title2).foregroundStyle(value > 0 ? color : .secondary)
      Text("\(value)").font(.title.weight(.semibold)).monospacedDigit()
      Text(title).font(.caption).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
  }
}

/// フォルダ1行。左にアイコン、右に Finder で表示と（あれば）追加の操作。
struct PathRow: View {
  let path: String
  var symbol = "folder.fill"
  var tint: Color = .secondary
  var onExclude: (() -> Void)?
  var onRemove: (() -> Void)?
  var removeHint: String?

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: symbol).foregroundStyle(tint)
      Text(shortPath(path)).lineLimit(1).truncationMode(.middle).help(path)
      Spacer()
      Button { revealInFinder(path) } label: { Image(systemName: "magnifyingglass") }
        .buttonStyle(.borderless).help(L("Show in Finder"))
      if let onExclude {
        Button(L("Exclude"), action: onExclude).controlSize(.small)
          .help(L("Exclude this folder and remove the “Git” tag inside it"))
      }
      if let onRemove {
        Button(action: onRemove) { Image(systemName: "minus.circle") }
          .buttonStyle(.borderless)
          .help(removeHint ?? L("Stop excluding"))
          .accessibilityLabel(removeHint ?? L("Stop excluding"))
      }
    }
  }
}

struct ResultTab: View {
  @ObservedObject var model: Model

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if let r = model.record {
          lastRun(r)
        } else {
          GroupBox {
            Text(L("No sync has run yet. Click Sync Now or wait for the next scheduled run."))
              .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(6)
          }
        }
      }
      .padding(.vertical, 4)
    }
  }

  @ViewBuilder
  func lastRun(_ r: RunRecord) -> some View {
    let failed = r.exitCode != 0
    let warned = !r.warnings.isEmpty
    GroupBox {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Image(systemName: failed ? "xmark.octagon.fill" : warned ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .foregroundStyle(failed ? .red : warned ? .orange : .green)
          Text(failed ? L("The last sync did not finish") : warned ? L("The last sync finished with warnings") : L("The last sync finished successfully"))
            .font(.headline)
          Spacer()
          Text(displayDate(r.end)).foregroundStyle(.secondary)
        }
        if r.dryRun {
          Text(L("This was a dry run (--dry-run), so no tags were changed.")).font(.callout).foregroundStyle(.secondary)
        }
        HStack {
          StatView(title: L("Unchanged"), value: r.keep, symbol: "tag.fill", color: .blue)
          StatView(title: L("Tagged"), value: r.added.count, symbol: "plus.circle.fill", color: .green)
          StatView(title: L("Untagged"), value: r.removed.count, symbol: "minus.circle.fill", color: .orange)
        }
      }
      .padding(6)
    }

    if !r.added.isEmpty || !r.removed.isEmpty {
      GroupBox(L("Changed folders")) {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(r.added, id: \.self) { path in
            PathRow(path: path, symbol: "plus.circle.fill", tint: .green,
                    onExclude: model.excludes.contains(where: { isInside(path, $0) }) ? nil : { model.addExclusion(path) })
          }
          ForEach(r.removed, id: \.self) { PathRow(path: $0, symbol: "minus.circle.fill", tint: .orange) }
        }
        .padding(6)
      }
    }

    if r.permissionProblem == true || r.warnings.contains(where: { $0.contains("Operation not permitted") }) {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: "lock.fill").foregroundStyle(.orange)
        Text(L("Some folders could not be read. Reposlet may not have Full Disk Access. Check that it is switched on; if it is, remove it from the list and add it again."))
          .font(.callout).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button(L("Open Settings")) {
          NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!)
        }
      }
    }

    if !r.warnings.isEmpty {
      GroupBox(L("Warnings (%d)", r.warnings.count)) {
        ScrollView {
          Text(r.warnings.joined(separator: "\n"))
            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
        .frame(height: min(CGFloat(r.warnings.count) * 16 + 12, 120))
      }
    }

    DisclosureGroup(L("Log of this run")) {
      ScrollView {
        Text(r.log.isEmpty ? L("(no output)") : r.log)
          .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).padding(6)
      }
      .frame(height: 140)
      .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
    }
  }
}

struct TaggedTab: View {
  @ObservedObject var model: Model

  @State private var paths: [String] = []
  @State private var loading = false
  @State private var refresh = 0

  private struct TagSearchRequest: Equatable {
    let roots: [String]
    let refresh: Int
  }

  var body: some View {
    // 除外直後は Spotlight に古い結果が残ることがある。
    let scope = model.searchScope
    let visible = paths.filter(scope.includes)
    let updating = model.busy || model.syncing
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(L("Folders with the “Git” tag (%d)", visible.count)).font(.headline)
        if loading { ProgressView().controlSize(.small) }
        Spacer()
        Button { refresh += 1 } label: { Image(systemName: "arrow.clockwise") }
          .buttonStyle(.borderless).help(L("Reload")).disabled(loading || updating)
      }
      List(visible, id: \.self) { path in
        PathRow(path: path, symbol: "tag.fill", tint: .blue, onExclude: { model.addExclusion(path) })
      }
      .listStyle(.inset(alternatesRowBackgrounds: true))
      Text(L("Found with Spotlight. Newly tagged folders may take a moment to appear."))
        .font(.caption).foregroundStyle(.secondary)
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      refresh += 1
    }
    // 一覧が表示されている間だけ検索し、同期や除外処理の完了後にも更新する。
    .task(id: updating ? nil : TagSearchRequest(roots: scope.roots, refresh: refresh)) {
      guard !updating else { loading = false; return }
      loading = true
      let result = await Task.detached(priority: .utility) { (taggedPaths(in: scope.roots) ?? []).sorted() }.value
      guard !Task.isCancelled else { return }
      paths = result
      loading = false
    }
  }
}

extension Notification.Name {
  static let findRepository = Notification.Name("findRepository")
  static let findChangedFile = Notification.Name("findChangedFile")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
  let model = Model()
  var window: NSWindow?
  var settingsWindow: NSWindow?
  private var statusMenu: RepositoryStatusMenu?
  private var checkingForUpdates = false

  @objc func showSettings(_ sender: Any?) {
    presentSettings(nil)
  }

  @objc func showAbout(_ sender: Any?) {
    NSApp.orderFrontStandardAboutPanel(sender)
    NSApp.activate()
  }

  @objc func checkForUpdates(_ sender: Any?) {
    guard !checkingForUpdates else { return }
    checkingForUpdates = true
    Task {
      defer { checkingForUpdates = false }
      let alert = NSAlert()
      var releasePage: URL?
      do {
        guard let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
          throw URLError(.cannotParseResponse)
        }
        let release = try await ReposletRelease.latest()
        let available = try release.isNewer(than: currentVersion)
        alert.messageText = available ? L("An Update Is Available") : L("No Update Available")
        alert.informativeText = L("Installed version %@ · Latest release %@", currentVersion, release.tag)
        if available {
          releasePage = release.page
          alert.addButton(withTitle: L("Open Release Page"))
        }
      } catch {
        alert.messageText = L("Could Not Check for Updates")
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
      }
      alert.addButton(withTitle: L("Close"))
      NSApp.activate()
      if alert.runModal() == .alertFirstButtonReturn, let releasePage { NSWorkspace.shared.open(releasePage) }
    }
  }

  func presentSettings(_ page: SettingsPage?) {
    if let page { model.settingsPage = page }
    if settingsWindow == nil {
      let view = SettingsView(model: model, draft: model.settings)
      let panel = NSWindow(contentViewController: NSHostingController(rootView: view))
      panel.styleMask = [.titled, .closable]
      panel.title = L("Settings")
      panel.titlebarAppearsTransparent = true
      panel.titlebarSeparatorStyle = .none
      panel.isReleasedWhenClosed = false
      panel.delegate = self
      if let content = panel.contentView { panel.setContentSize(content.fittingSize) }
      panel.center()
      settingsWindow = panel
    }
    if let settingsWindow { presentWindow(settingsWindow) }
  }

  func windowWillClose(_ notification: Notification) {
    if notification.object as? NSWindow === settingsWindow { settingsWindow = nil }
    if notification.object as? NSWindow === window {
      window = nil
      model.canSearchChangedFiles = false
    }
    if window == nil, settingsWindow == nil { NSApp.setActivationPolicy(.accessory) }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    showRepositories()
    return false
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    buildMenu()
    statusMenu = RepositoryStatusMenu(appDelegate: self)
    model.openSettings = { [weak self] page in self?.presentSettings(page) }
    model.onLanguageChange = { [weak self] in
      self?.settingsWindow?.title = L("Settings")
      self?.window?.title = L("Repositories")
      self?.buildMenu()
      self?.statusMenu?.buildMenu()
      self?.model.objectWillChange.send()
    }
    showRepositories()
  }

  func showRepositories(navigation: RepositoryNavigation? = nil) {
    if let navigation { model.repositoryNavigation = navigation }
    if let window {
      presentWindow(window)
      return
    }

    let workspace = RepositoryWorkspace(model: model, inventory: model.repositories)
    let window = NSWindow(contentViewController: NSHostingController(rootView: workspace))
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.title = L("Repositories")
    window.titlebarAppearsTransparent = true
    window.toolbarStyle = .unified
    window.titlebarSeparatorStyle = .none
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.contentMinSize = NSSize(width: 880, height: 620)
    let screen = window.screen?.visibleFrame.size ?? NSSize(width: 1240, height: 860)
    window.setContentSize(NSSize(width: min(1180, screen.width - 40), height: min(800, screen.height - 40)))
    window.center()
    self.window = window
    presentWindow(window)
  }

  private func presentWindow(_ window: NSWindow) {
    if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }

  @objc private func findRepository(_ sender: Any?) {
    NotificationCenter.default.post(name: .findRepository, object: nil)
  }

  @objc private func findChangedFile(_ sender: Any?) {
    NotificationCenter.default.post(name: .findChangedFile, object: nil)
  }

  @objc private func refreshRepositories(_ sender: Any?) {
    model.repositories.refresh()
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(showSettings(_:)), #selector(showAbout(_:)): return true
    case #selector(checkForUpdates(_:)): return !checkingForUpdates
    default: break
    }
    guard let window, NSApp.keyWindow === window, window.attachedSheet == nil else { return false }
    return menuItem.action != #selector(findChangedFile(_:)) || model.canSearchChangedFiles
  }

  /// メニューバーを作る（言語を変えたときも作り直す）
  func buildMenu() {
    let mainMenu = NSMenu()
    let appItem = NSMenuItem()
    mainMenu.addItem(appItem)
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: L("About Reposlet"), action: #selector(showAbout(_:)), keyEquivalent: "").target = self
    appMenu.addItem(withTitle: L("Check for Updates…"), action: #selector(checkForUpdates(_:)), keyEquivalent: "").target = self
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: L("Settings…"), action: #selector(showSettings(_:)), keyEquivalent: ",").target = self
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: L("Quit Reposlet"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    let editItem = NSMenuItem()
    mainMenu.addItem(editItem)
    let editMenu = NSMenu(title: L("Edit"))
    editMenu.addItem(withTitle: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: L("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: L("Search repositories"), action: #selector(findRepository(_:)), keyEquivalent: "k").target = self
    editMenu.addItem(withTitle: L("Search changed files"), action: #selector(findChangedFile(_:)), keyEquivalent: "f").target = self
    editItem.submenu = editMenu
    let windowItem = NSMenuItem()
    mainMenu.addItem(windowItem)
    let windowMenu = NSMenu(title: L("Window"))
    windowMenu.addItem(withTitle: L("Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    windowMenu.addItem(withTitle: L("Refresh repositories"), action: #selector(refreshRepositories(_:)), keyEquivalent: "r").target = self
    windowItem.submenu = windowMenu
    NSApp.mainMenu = mainMenu
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    if !model.syncing && !model.busy { model.load() }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

// MARK: - 起動

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "--run": exit(runFromCommandLine(Array(arguments.dropFirst())))
case "--untag": exit(untagFromCommandLine(Array(arguments.dropFirst())))
case "--version":
  print("Reposlet \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")")
  exit(0)
default: break
}
MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.regular)
  app.run()
}
