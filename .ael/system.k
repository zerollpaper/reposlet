import ael
import ael.impl
import ael.ref

ael.Component("discovery") {
    title = "リポジトリの探索"
    statement = "設定された探索フォルダから、対象のGitリポジトリと作業ツリーを見つける。"
    preserves = [ref.invariant("respect_search_scope")]
}

impl.Bind(ref.component("discovery")) {
    owns = [impl.glob("Sources/RepositoryDiscovery.swift")]
    code = [impl.file("Sources/RepositoryDiscovery.swift")]
}

ael.Component("git_state") {
    title = "作業ツリーのGit状態"
    statement = "指定された作業ツリーの状態を読み、共有するGitディレクトリを監視対象に含める。"
    preserves = [ref.invariant("linked_worktree_identity")]
}

impl.Bind(ref.component("git_state")) {
    owns = [impl.glob("Sources/RepositoryGit.swift"), impl.glob("Sources/RepositoryChangeMonitor.swift")]
    code = [impl.file("Sources/RepositoryGit.swift")]
}

ael.Component("outside_scope") {
    title = "設計ルールの対象外"
    statement = "探索とGit状態の設計ルールに含まれないファイルをまとめる。"
}

impl.Bind(ref.component("outside_scope")) {
    owns = [impl.glob("**")]
}

ael.Invariant("respect_search_scope") {
    title = "探索範囲と除外"
    statement = "設定された探索範囲と除外を守り、別の場所を示すシンボリックリンクをたどらない。"
    category = "safety"
    scope = [ref.component("discovery")]
}

impl.Bind(ref.invariant("respect_search_scope")) {
    verified_by = [impl.file("Tests/RepositoryChecks.swift", purpose = "明示除外、隠しフォルダ、シンボリックリンクに置き換わった探索ルートを検証する。")]
}

ael.Invariant("linked_worktree_identity") {
    title = "作業ツリー固有のHEAD"
    statement = "リンクされた作業ツリーのHEADをその作業ツリーから読み、共有するGitディレクトリも監視対象にする。"
    category = "consistency"
    scope = [ref.component("git_state")]
}

impl.Bind(ref.invariant("linked_worktree_identity")) {
    verified_by = [impl.file("Tests/RepositoryChecks.swift", purpose = "リンクされた作業ツリー自身のHEADと、共有Gitディレクトリを含む監視先を検証する。")]
}
