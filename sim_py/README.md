# sim_py/ — Python Golden Model と コミットログ比較ツール

RTL実装の前に仕様を確定させ、かつRTLのバグを1命令単位で即座に特定するための **リファレンスシミュレータ（正解生成器）** と **突合スクリプト** を配置します。

---

## ファイル構成

```text
sim_py/
├── README.md
├── golden_sim.py    # ELFローダ + 命令レベルGolden Model（コミットログ & 最終メモリダンプ出力）
└── diff_commits.py  # golden.log と rtl.log を比較し、最初の不一致命令を特定するスクリプト
```

---

## コミットログ仕様（Spike方式）

Golden Model と RTLテストベンチ（`verif/sim_main.cpp`）の双方から、1命令リタイアするごとに以下の情報を記録したログを出力します。

- `warp_id`, `thread_id`（C1〜C3では固定 `0, 0`）
- `PC`（命令アドレス）
- `inst`（32bit命令ワード）
- `rd`, `wdata`（レジスタ書き込み先と値。書き込み無し命令は `-` 等）
- `mem_addr`, `mem_wdata`（ストア命令時のメモリアドレスと値）

### 比較ルール（`diff_commits.py`）

1. **C1〜C3・G1〜G3（単一スレッド / 単一Warp）:**
   - ログ全体を先頭行から末尾まで **完全一致** で比較します。
2. **G4以降（マルチWarp）:**
   - スケジューラ（RR / GTO等）によってWarp間の実行順序が前後するため、ログを **`(warp_id, thread_id)` ごとのストリームに分離** し、各スレッドの命令列が順序通りに完全一致するかを比較します。

---

## 実行方法（想定コマンド）

```bash
# 1. Golden Modelで正解ログと最終メモリダンプを生成
python3 sim_py/golden_sim.py build/00_add_scalar.elf \
  --mode=c1 --log=build/golden.log --dump=build/golden_mem.bin

# 2. RTLシミュレーション結果のコミットログと比較
python3 sim_py/diff_commits.py build/golden.log build/rtl.log
```
