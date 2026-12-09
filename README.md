# rv-simt — 現代GPUを理解・研究するためのミニチュアRISC-V SIMT GPU

> **CPU教育の「単一サイクル → マルチサイクル → 5段パイプラインMIPS」の延長線上で、「1段階につき1概念」を積み上げ、現代SIMT GPUの本質を自分の手で作りながら腹落ちさせる教育・研究用プロジェクト**

---

## 1. コンセプトとGoal

- **教育用Goal:** 初学者が「CPUはどうやって高速化しているのか（C1〜C3）」と「GPUはなぜ別のアプローチ（SIMT・マルチワープ・Coalescing・Shared Memory）を採るのか（G1〜G7）」を順を追って理解し、最終的に [Vortex](../README.md) 等の実戦級GPGPUコードを読めるようになる**道標（マイルストーン）**をつくる。
- **研究用Goal:** 開発者自身がハードウェア・ソフトウェアの隅々まで完全に理解・制御でき、Warpスケジューラ・メモリ階層・専用演算器などの研究アイデアを即座に試せる**検証済みの実験場（テストベッド）**をつくる。

---

## 2. プロジェクトの基本方針（確定事項）

1. **ISA・ツールチェーン:** `RV32I`（G1以降で乗算 `Zmmul` 追加）＋ 無改造の標準 `riscv32-unknown-elf-gcc` を使用する。
   - スレッド識別：`csrr`（読み出し専用カスタムCSR）
   - 独自命令：`BAR.SYNC`（ブロック内同期）と `EXIT`（終了）のみ
   - 分岐発散：コンパイラ改造を避けるため、ハードウェア自律再収束（**最大呼び出し深さ＋最小PC優先**）を採用する。Warp内同期および発散領域内バリアは仕様上禁止。
2. **段階的進化とディレクトリ方針（差分学習モデル）:**
   - 最初から将来対応の複雑な配線（`valid/ready` 等）を初期段階に持ち込まない。
   - **各段階を独立したディレクトリにフルコピーして進化**させ、モジュール名と主要信号名だけを揃えることで、前段階との `diff` 自体を教材として読めるようにする。
3. **検証方針（コミットログ照合＋ダンプ照合）:**
   - 最終メモリダンプの比較だけでなく、Python Golden ModelとRTLの双方から **1命令ごとのコミットログ**（`PC, inst, rd, wdata, mem_addr, mem_wdata`）を出力し、最初の不一致命令を即座に特定する（Spike方式）。
   - **C1〜C3・G1〜G3:** ログ全体を先頭から完全一致比較
   - **G4以降（マルチWarp）:** `(warp_id, thread_id)` 単位のストリームに分離して順序比較

---

## 3. 段階的ロードマップ（CPU編 C1〜C3 → GPU編 G1〜G7）

**C1（シングルサイクル）を共通の土台**として、CPU進化ライン（C1→C2→C3）とGPU進化ライン（C1→G1→G2→G3→G4→G5→G6→G7）を展開します。

| ID | 段階名 | 新しく導入する概念（1段階1概念） | この段階で体感・証明すること | 対応カーネル |
| :--- | :--- | :--- | :--- | :--- |
| **C1** | **Single-Cycle RV32I** | 基本データパス・制御（組合せ回路メモリ・即応答、`valid/ready` なし） | 1クロックで1命令が完結する構造の全体像、GCC＋ELF＋コミットログ検証基盤の疎通 | `00_add_scalar` |
| **C2** | **Multi-Cycle RV32I** | FSM制御、**可変レイテンシメモリ（ここで初めて `valid/ready` 導入）** | 命令を複数サイクルに分解し、メモリの応答を「待つ」仕組み | `00_add_scalar` |
| **C3** | **5-Stage Pipelined CPU** | パイプラインレジスタ、ハザード検出、フォワーディング、分岐フラッシュ | **CPUの戦い方**：複雑な制御回路でデータ依存・分岐遅延を強引に抑え込むコスト | `00_add_scalar` |
| **G1** | **SIMD化（1 Warp × 4レーン）**<br>*(C1ベースで構築)* | 4並列ALU・レジスタファイル、`Zmmul`、`csrr`（`tid` 取得） | パイプラインと切り離して、SIMT（1命令で複数データを処理する基本形）を純粋に理解 | `01_vecadd` |
| **G2** | **分岐発散と再収束**<br>*(G1の拡張)* | スレッド別PC、呼び出し深さカウンタ（`x1` 追跡）＋Min-PC選択器 | `if-else` やループでマスクが割れ、合流点で自動的に再収束する仕組み | `02_relu_div` |
| **G3** | **1 Warp パイプライン＋高遅延メモリ** | パイプライン化、Scoreboard（フォワーディングなし）、高遅延DRAM（30〜100サイクル） | **GPUの弱点の体感**：1 Warpだけではメモリ待ちと依存でストールだらけになりIPCが激減する | `03_mem_stream` |
| **G4** | **Multi-Warp ＋ スケジューラ** | 4 Warp分のレジスタ・PC、Warp Scheduler（RR / GTO切替可能）、トレース可視化 | **教材の最大の山場（C3との対比）**：別Warpへの切り替えでフォワーディングもキャッシュもなく遅延が埋まる | `03_mem_stream` |
| **G5** | **Memory Coalescer** | 8レーン化（32Bライン幅）、連続アドレスの1トランザクション結合、Local Memインターリーブ切替 | 連続アクセスとストライド2アクセスで発行トランザクション数と性能が劇的に変わる物理現象 | `04_coalesce_bench` |
| **G6** | **Shared Memory ＋ `BAR.SYNC`** | 8バンク・スクラッチパッドメモリ（バンク競合ストール）、スレッド別 `at_barrier` フラグ | ブロック内データ共有とバンク競合の回避、タイル化行列積（Tiled MatMul）の高速化 | `05_matmul_tiled` |
| **G7** | **L1キャッシュ ＋ MSHR ＋ 性能カウンタ** | 簡易L1Dキャッシュ、最小MSHR（Non-blocking Load）、ハードウェア性能カウンタ群 | **研究テストベッドの完成**：ミス時にも他Warpや後続命令を止めない現代的メモリ階層 | `05_matmul_tiled` |

---

## 4. リポジトリ構成

各ディレクトリに配置された `README.md` に詳細な仕様と実行方法を記載しています。

```text
rv-simt/
├── README.md                  # 本ドキュメント（プロジェクト概要・全体像）
├── TASKS.md                   # プロジェクト進捗管理・各ステージのGoalとタスクシート
├── Dockerfile                 # RISC-V GCC / Verilator / uv 開発コンテナ定義
├── Makefile                   # ビルド・Golden Model・RTL検証の一括実行
├── pyproject.toml             # uv Python依存管理 (pyelftools)
├── docs/                      # 実行計画書・開発ノート・各段階の解説記事
│   ├── README.md
│   ├── architecture_plan.md
│   └── dev_notes.md
├── sw/                        # 全段階共通のソフトウェア環境（リンカスクリプト・crt0・カーネル群）
│   └── README.md
├── sim_py/                    # Python Golden Model ＋ コミットログ比較ツール
│   └── README.md
├── stages/                    # 段階別の独立RTL（diffで学習できる構造）
│   └── README.md
├── verif/                     # Verilator C++テストハーネス ＋ cocotb単体テスト
│   └── README.md
└── tools/                     # 実行トレース可視化ツール（G4以降）
    └── README.md
```

---

## 5. クイックスタート（Docker + uv）

```bash
# 1. 開発イメージのビルド（初回のみ）
make docker-build

# 2. コンテナ内で全テスト（C1 + C2 + C3 + G1 + G2 + G3）を実行
docker run --rm -u $(id -u):$(id -g) \
  -e UV_CACHE_DIR=/tmp/uv-cache -e UV_PROJECT_ENVIRONMENT=/tmp/venv \
  -v $(pwd):/work -w /work rv-simt-env:latest make all
```

全体の進捗管理・各ステージの完了条件（Goal）は **[TASKS.md](./TASKS.md)** で管理しています（現在は **CPU編 C1〜C3 ＋ GPU基礎 G1〜G3 完了**、次は **G4: Multi-Warp ＋ スケジューラ**）。
