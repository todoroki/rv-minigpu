# verif/ — Verilator C++ ハーネス と cocotb 単体テスト

RTLシミュレーションを実行し、ELFバイナリのロードおよびコミットログ（`rtl.log`）の出力、さらに個別モジュールの単体テストを担当します。

---

## ディレクトリ構成

```text
verif/
├── README.md
├── sim_main.cpp    # Verilator C++ テストハーネス
└── unit_tests/     # cocotb (Python) によるモジュール単体テスト（Coalescer・バンク競合など）
```

---

## `sim_main.cpp` の役割

1. **ELFローダ:** 指定された `.elf` ファイルを読み込み、命令メモリ・Global Memory（`.rodata`, `.data`）へ展開し、`.bss` セクションをゼロ初期化します。
2. **クロック駆動とメモリモデル:**
   - C1 / G1 / G2：組合せ回路・1サイクル即応答メモリとして動作
   - C2 / C3 / G3以降：`valid/ready` ハンドシェイクと設定されたDRAM遅延（例：30〜100サイクル）を模擬
3. **コミットログ・ダンプ出力:**
   - 毎サイクルRTLのコミットポートを監視し、`sim_py/golden_sim.py` と同一フォーマットの `rtl.log` を出力します。
   - 全スレッドが `EXIT` 命令を実行して終了した時点で最終メモリダンプを出力します。

---

## `unit_tests/`（cocotb）の役割

フルシステムで再現しづらいエッジケース（例：G5のMemory Coalescerのマスク境界、G6のShared Memory 8バンク競合パターン、G7のMSHR満杯時の挙動など）を、Pythonテストベンチでピンポイントに検証します。
