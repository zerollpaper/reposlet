# Reposlet

- 構成と操作は [README.md](README.md) を参照する。リポジトリ探索やGit状態を変更したら `zsh tools/check-repositories.sh` を実行する。
- 探索範囲と作業ツリーの扱いは [AELの仕様](.ael/system.k) を参照する。対象を修正する前に [AEL 0.3.0](https://github.com/0xff-ai/ael/releases/tag/v0.3.0) で `ael --no-daemon contract <ファイル>` を実行し、修正後に `ael --no-daemon check --strict` と既存テストを通す。
- Swiftの設計条件はファイル単位で結び付け、探索や作業ツリーの振る舞いは既存のSwiftテストで確認する。
