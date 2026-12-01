# stages/ — 段階別 SystemVerilog RTL（差分学習モデル）

各ステージのRTLを独立したディレクトリに配置します。  
将来ステージの複雑な配線（`valid/ready` 等）を初期段階に持ち込まず、**前段階のディレクトリをフルコピーして「1段階につき1概念」だけを追加する** 方針をとります。

---

## ステージ一覧

### CPU進化ライン（C1 → C2 → C3）
- `c1_single_cycle/` : 単一サイクル RV32I（組合せ回路メモリ・即応答、`valid/ready` なし）
- `c2_multi_cycle/`  : マルチサイクル RV32I（FSM制御、可変レイテンシメモリ、`valid/ready` 初導入）
- `c3_pipelined_cpu/`: 5段パイプライン CPU（ハザード検出、フォワーディング、分岐フラッシュ）

### GPU進化ライン（C1 → G1 → G2 → G3 → G4 → G5 → G6 → G7）
- `g1_single_warp/`  : SIMD化（1 Warp × 4レーン、`Zmmul`、`csrr`）※C1ベース
- `g2_divergence/`   : 分岐発散と自律再収束（スレッド別PC、最大深さ＋最小PC選択器）
- `g3_warp_pipeline/`: 1 Warpパイプライン＋Scoreboard＋高遅延DRAM
- `g4_multi_warp/`   : 4 Warp化＋Warp Scheduler（RR/GTO）＋トレース可視化
- `g5_coalescer/`    : 8レーン化＋Memory Coalescer＋Local Memoryインターリーブ
- `g6_shared_mem/`   : 8バンクShared Memory（バンク競合ストール）＋ `BAR.SYNC`
- `g7_l1_mshr/`      : 簡易L1Dキャッシュ＋最小MSHR＋性能カウンタ

---

## モジュール構成・`diff` 学習のルール

学習者が `diff -ru stages/c1_single_cycle stages/g1_single_warp` のように差分だけで進化を追えるよう、基本モジュール名と主要信号名を全ステージで揃えます。

- `fetch.sv` : 命令フェッチ・PC更新（G2以降はスレッド別PCと再収束調停）
- `decode.sv` : RV32I / Zmmul / CSR / `BAR.SYNC` / `EXIT` デコード
- `execute.sv` : ALU演算・分岐判定（G1以降はレーン数分並列化）
- `lsu.sv` : ロード/ストア（G5以降はCoalescer、G6以降はShared Mem調停を接続）
- `writeback.sv` : レジスタファイル書き戻し・コミット通知
- `top.sv` : 上記モジュールとコア全体・メモリ境界の接続
