# タスクシート（進捗・Goal管理表）

本ファイルは、`rv-simt` プロジェクトの各ステージにおける **Goal（完了条件）** と具体的な作業タスクを管理するためのタスクシートです。  
原則として **「1段階を完全にPASSさせてから次の段階へ進む」** ことで、デバッグの迷走を防ぎます。

---

## 全体ステータス一覧

| ID | 段階名 | Goal（この段階が終わったら達成していること） | ステータス |
| :--- | :--- | :--- | :--- |
| **Doc** | **プロジェクト基盤・設計固定** | 方針確定、ディレクトリ構成・各README・タスクシート整備 | `[x] Done` |
| **C1** | **Single-Cycle RV32I** | `00_add_scalar` のELF生成、Python Golden ModelとC1 RTLのコミットログ・メモリダンプ完全一致 | `[x] Done` |
| **C2** | **Multi-Cycle RV32I** | `valid/ready` メモリI/FとFSM制御を導入し、`00_add_scalar` 等3カーネルがGoldenと完全一致 | `[x] Done` |
| **C3** | **5-Stage Pipelined CPU** | ハザード検出・フォワーディング・フラッシュを実装し、`00_pipe_hazard` 等4カーネルが完全一致 | `[x] Done` |
| **G1** | **SIMD化 (1 Warp × 4レーン)** | 4並列演算、`Zmmul`、`csrr(tid)` を実装し、`01_vecadd` がGoldenと完全一致 | `[x] Done` |
| **G2** | **分岐発散と再収束** | スレッド別PCと「最大深さ＋最小PC優先」再収束を実装し、`02_relu_div` が完全一致 | `[x] Done` |
| **G3** | **1 Warp パイプライン＋高遅延DRAM** | パイプライン＋Scoreboard＋高遅延メモリで `03_mem_stream` が一致（低IPCを実測） | `[x] Done` |
| **G4** | **Multi-Warp ＋ スケジューラ** | 4 Warp化＋RR/GTOスケジューラ＋可視化ツール稼働。`03_mem_stream` で遅延隠蔽を証明 | `[ ] Next` |
| **G5** | **Memory Coalescer** | 8レーン化＋Coalescer＋Local Mem実装。`04_coalesce_bench` でストライド差を計測 | `[ ] Todo` |
| **G6** | **Shared Memory ＋ `BAR.SYNC`** | 8バンクShared Mem（競合ストール）＋バリア実装。`05_matmul_tiled` が完全一致 | `[ ] Todo` |
| **G7** | **L1キャッシュ ＋ MSHR ＋ 性能カウンタ** | 簡易L1D＋最小MSHR＋性能カウンタ実装。`05_matmul_tiled` で研究用ベンチマーク完成 | `[ ] Todo` |

---

## マイルストーン詳細チェックリスト

### Phase 0: 共通基盤と C1（Single-Cycle RV32I）— ★完了

**Goal:** 他の段階には一切手を広げず、最小の単一サイクルRISC-V CPUで「Cコード → ELF → Python正解モデル ⇔ Verilator RTL の1命令単位自動比較（`PASS`）」のループを確立する。

- [x] **0-1. ソフトウェア環境 (`sw/`) の構築**
  - [x] `sw/common/link.ld`（メモリマップ配置）の作成
  - [x] `sw/common/crt0.S`（`sp` 設定 → `main()` 呼出 → `EXIT` 発行）の作成
  - [x] `sw/common/tiny_gpu.h`（CSR読み出し、`BAR.SYNC` / `EXIT` マクロ定義）の作成
  - [x] `sw/kernels/00_add_scalar/` の作成と `riscv64-unknown-elf-gcc` でのELFビルド確認
- [x] **0-2. Python Golden Model (`sim_py/`) の構築**
  - [x] `sim_py/golden_sim.py`：ELFローダ（`.bss` ゼロ初期化含む）と `RV32I` 命令実行ループの実装
  - [x] 1命令ごとのコミットログ（`golden.log`）および終了時メモリダンプ出力の実装
  - [x] `sim_py/diff_commits.py`：2つのコミットログを突合し、最初の不一致命令を報告するスクリプト作成
- [x] **0-3. Verilator テストハーネス (`verif/`) の構築**
  - [x] `verif/sim_main.cpp`：ELFロード、`.data`/`.bss` 初期化、RTLシミュレーション駆動、コミットログ（`rtl.log`）出力
- [x] **0-4. C1 RTL (`stages/c1_single_cycle/`) の実装と検証**
  - [x] 5モジュール構成（`fetch.sv`, `decode.sv`, `execute.sv`, `lsu.sv`, `writeback.sv`）＋ `top.sv` の実装（`valid/ready` なしの組合せメモリ接続）
  - [x] `00_add_scalar` を実行し、`diff_commits.py golden.log rtl.log` と最終メモリダンプが `PASS` することを確認

---

### Phase 1: CPU進化ライン（C2 〜 C3）

#### C2: Multi-Cycle RV32I — ★完了
**Goal:** メモリの `valid/ready` ハンドシェイクとFSM制御を導入し、「命令を複数サイクルに分けて実行し、メモリ応答を待つ」仕組みを確立する。
- [x] `stages/c1_single_cycle/` をベースに `stages/c2_multi_cycle/` を構築（C3へ直結する `decode`/`regfile`/`execute`/`lsu`/`control_fsm` 分割）
- [x] ハーバード分離型の命令フェッチ・データメモリアクセスに `valid/ready` ハンドシェイク（FF出力ドライブ）を導入
- [x] 5状態FSM（IF / ID / EX / MEM / WB）の実装
- [x] 可変遅延（`1 / 30`）およびランダムウェイト・バックプレッシャ（`--random-wait --seed 42`）で `00_add_scalar`, `00_rv32i_edge`, `03_mem_stream` 全PASS

#### C3: 5-Stage Pipelined CPU — ★完了
**Goal:** GPU（G4）との対比対象となる「古典的5段パイプラインCPU」を完成させ、CPUがハザード対策に払うハードウェアコストと高遅延メモリでの限界を体感する。
- [x] `stages/c3_pipelined_cpu/` の作成（IF/ID/EX/MEM/WB パイプラインレジスタ＋C2部品流用）
- [x] データハザード検出ユニット（Load-use ストール）とフォワーディングパス（EX/MEM, MEM/WB, WB→ID, Store `rs2`, JALRターゲット）の実装
- [x] 分岐予測（Not-taken仮定）とミス時2命令フラッシュ・`exit_in_pipe` ドレインの実装
- [x] `00_add_scalar`, `00_rv32i_edge`, `00_pipe_hazard`, `03_mem_stream`（`dmem=1/30/100`, `random-wait`）で `diff_commits.py` `PASS` ＋ C1/C2/C3・G3比較計測

---

### Phase 2: GPU基礎ライン（G1 〜 G4）

#### G1: SIMD化（1 Warp × 4レーン）— ★完了
**Goal:** C1のシンプルな単一サイクル構造をベースに、パイプライン無しで「1命令を4スレッド同時に実行するSIMTの基本」を動かす。
- [x] `stages/c1_single_cycle/` を `stages/g1_single_warp/` にコピー
- [x] ALU・レジスタファイルを4レーン並列化、`Zmmul`（`mul` / `mulh` / `mulhsu` / `mulhu`）追加
- [x] `csrr` による `tid` / `wid` / `num_threads` / `num_warps` 取得対応
- [x] Python Golden Modelに1 Warp・4レーンモードを追加（OOB・分岐発散検出含む）
- [x] `sw/kernels/01_vecadd/` を実行し、全4レーンのコミットログとDMEMダンプが一致して `PASS`

#### G2: 分岐発散と再収束 — ★完了
**Goal:** コンパイラ改造なしで `if-else` や `for` ループを含むCカーネルが正しく分岐・合流（再収束）するようにする。
- [x] `stages/g1_single_warp/` を `stages/g2_divergence/` にコピー
- [x] 独立モジュール `reconverge.sv`（最大深さ＋最小PC優先）、スレッド別PC、呼び出し深さカウンタ（`x1` 追跡・オーバーフロー/アンダーフロー検出）の実装
- [x] 非アクティブレーンのレジスタ/DMEM書き込み・読み出し（OOBチェック含む）の完全抑止
- [x] Python Golden Modelへの分岐発散ロジック・SIMT効率メトリクス反映
- [x] `sw/kernels/02_relu_div/`（全7パターン・個別 `EXIT` 含む）および回帰テスト（`00_add_scalar`, `00_rv32i_edge`, `01_vecadd`）で `diff_commits.py` `PASS`

#### G3: 1 Warp パイプライン＋高遅延メモリ — ★完了
**Goal:** パイプライン化と高遅延DRAM（30〜100サイクル）を導入し、「1 Warpだけではメモリ待ちとRAW依存でストールだらけになる」ことを実測する。
- [x] `stages/g2_divergence/` を `stages/g3_warp_pipeline/` にコピー
- [x] GPU型 Split-Execution パイプライン（EX + LSU分離）＋ `scoreboard.sv`（フォワーディングなし）実装
- [x] タグ付き `valid/ready` 高遅延DRAMモデルの接続と `issue_seq` 整列検証（`mem-latency = 1 / 30 / 100`）
- [x] `sw/kernels/03_mem_stream/` および回帰4カーネルで `diff_commits.py` `PASS`
- [x] 1 Warp時のIPC・6状態ストール内訳を記録（`lat=100` で Warp IPC `0.045`、メモリ待ち `93.0%` を実測）

#### G4: Multi-Warp ＋ スケジューラ ★教材最大の山場
**Goal:** 4 Warp化とWarp Schedulerにより、フォワーディングもキャッシュも無しでメモリ遅延・データ依存が隠蔽されることを証明する。
- [ ] `stages/g3_warp_pipeline/` を `stages/g4_multi_warp/` にコピー
- [ ] 4 Warp分のレジスタファイル・スレッド別PC・Scoreboardへの拡張
- [ ] Warp Scheduler（`RR` / `GTO` パラメータ切替）の独立モジュール化
- [ ] `diff_commits.py` に `(warp_id, thread_id)` 分離比較モードを追加
- [ ] `tools/trace_viewer.py`（Warp状態＋レーン利用率の2軸可視化）の実装
- [ ] `03_mem_stream` でG3とG4のIPC比較・可視化を確認

---

### Phase 3: GPUメモリ階層・研究テストベッド（G5 〜 G7）

#### G5: Memory Coalescer
**Goal:** 8レーン化とMemory Coalescerを実装し、連続アクセスとストライドアクセスで発行トランザクション数・実行速度が劇的に変わることを示す。
- [ ] `stages/g4_multi_warp/` を `stages/g5_coalescer/` にコピーし、8レーン（32Bライン幅）へ拡張
- [ ] LSU境界にMemory Coalescerモジュールを実装（＋ `verif/unit_tests/` でcocotb単体テスト）
- [ ] Local Memory（`0x2000_0000` 空間）のインターリーブアクセス切替対応
- [ ] `sw/kernels/04_coalesce_bench/` で連続 vs ストライド2のトランザクション数・IPCを比較

#### G6: Shared Memory ＋ `BAR.SYNC`
**Goal:** 8バンク構成のShared Memoryとブロック同期命令 `BAR.SYNC` を実装し、タイル化行列積（Tiled MatMul）を高速に動かす。
- [ ] `stages/g5_coalescer/` を `stages/g6_shared_mem/` にコピー
- [ ] 8バンク・スクラッチパッドメモリ（`0x1000_0000` 空間）とバンク競合ストール機構の実装（cocotb単体テスト含む）
- [ ] スレッド別 `at_barrier` フラグと `BAR.SYNC` 制御の実装
- [ ] `sw/kernels/05_matmul_tiled/` で `diff_commits.py` `PASS` ＋ バンク競合の有無による性能差計測

#### G7: L1キャッシュ ＋ MSHR ＋ 性能カウンタ
**Goal:** 簡易L1データキャッシュと最小MSHR（Non-blocking Load）、ハードウェア性能カウンタを実装し、単一コア現代GPUの研究テストベッドを完成させる。
- [ ] `stages/g6_shared_mem/` を `stages/g7_l1_mshr/` にコピー
- [ ] 簡易L1Dキャッシュ＋最小MSHRの実装（ミス時に他Warpや非依存命令を止めない構造）
- [ ] 性能カウンタ群（総サイクル、発行命令数、各ストール要因、Coalesce率、キャッシュヒット率、バンク競合数）の実装
- [ ] `05_matmul_tiled` 等で全検証 `PASS` ＋ ベンチマークレポート出力
