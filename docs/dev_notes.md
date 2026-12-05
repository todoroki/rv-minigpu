# 開発ノート・つまずきポイント集（Dev Notes）

このドキュメントでは、`rv-simt` の各ステージを実装・検証する中で実際に直面したつまずきポイント、ツールチェーン/Dockerのノウハウ、設計判断の理由を記録します。

---

## C1（Single-Cycle RV32I）＆ G1（1-Warp SIMT）構築時の記録

### 1. コンパイラ・ツールチェーン編（`riscv64-unknown-elf-gcc`）

#### `-march=rv32i_zmmul` だけでは `csrr` が通らない
- **現象:** G1でスレッドID取得のため `csrr t0, 0xCC0` を追加し、`-march=rv32i_zmmul` でコンパイルしたところ、`Error: unrecognized opcode 'csrr ...', extension 'zicsr' required` でアセンブルエラーになった。
- **原因:** 近年のRISC-V ISA仕様および GCC 13.2 / binutils では、CSR命令が基本整数命令 `I` から `Zicsr` 拡張へ分離されている。
- **対策:** G1以降のコンパイルフラグを **`-march=rv32i_zmmul_zicsr`** に変更した。これにより、ハードウェア除算命令を含む `M` 拡張全体を有効化することなく、乗算（`MUL/MULH/MULHSU/MULHU`）＋ CSR命令のみを綺麗に出力できた。

#### `-mno-relax` / `-fno-builtin` / `-ffreestanding` の必要性
- **背景:** OSやC標準ライブラリ（newlib等）をリンクしない `-nostdlib` 環境では、以下のコンパイラ最適化が即座にバグやリンクエラーにつながる。
  - `-mno-relax`: `crt0.S` で `gp`（グローバルポインタ）を初期化しない場合、リンカ緩和（linker relaxation）による `gp` 相対アクセスへの変換を防ぐために必須。
  - `-fno-builtin -ffreestanding`: `-O2` で配列の初期化ループ等が暗黙に `memset` / `memcpy` 呼び出しに置換されるのを防ぐ。
  - `-mno-save-restore`: 関数プロローグ/エピローグでのランタイムヘルパ呼び出しを抑止する。

#### `-O2` 下で狙った命令を確実にテストする方法
- Cコードでリテラル定数同士を演算させると、`-O2` の定数畳み込みで命令自体が消えてしまう。
- `00_rv32i_edge` や `01_vecadd` では、`volatile` 配列からの読み込みと `__attribute__((noinline))` 関数を組み合わせ、ビルド時に出力される逆アセンブル（`build/*.dis`）を `grep` して実際に `mul`, `mulh`, `mulhsu`, `mulhu`, `sra`, `lb` 等が生成されていることを確認した。

---

### 2. Docker・Python (`uv`) 環境編

#### Docker によるツールチェーン隔離のメリット
- ホスト（Ubuntu 24.04）には `riscv64-unknown-elf-gcc` や `verilator` が入っていなかったが、`Dockerfile` で必要なパッケージだけをまとめたイメージ（`rv-simt-env:latest`）を用意したことで、ホスト環境を汚さず再現可能なビルド・検証ループを構築できた。

#### Docker コンテナ内での `uv` とファイル所有権の扱い
- **つまずきやすい点:** ホスト側の `.venv`（Python 3.13）とコンテナ内の Python（3.12）で環境が異なると、共有マウントした `.venv` がそのまま使えない。また、コンテナを `root` で実行すると `build/` 配下の成果物が `root` 所有になり、ホスト側で消せなくなる。
- **対策:** `docker run` 時に以下のオプションを組み合わせることで解決した。
  - `-u $(id -u):$(id -g)`：ホストと同じUID/GIDで実行し、生成物の所有権を統一
  - `-e UV_PROJECT_ENVIRONMENT=/tmp/venv -e UV_CACHE_DIR=/tmp/uv-cache`：コンテナ内の一時領域に `uv` 用の仮想環境を分離し、ホストの `.venv` と衝突させない

---

### 3. RTL・Verilator 編

#### `verilator -Wall` の `UNUSEDSIGNAL` 警告
- **現象:** Verilator は `-Wall` 指定時、ビットの一部しか使わない信号に対しても `UNUSEDSIGNAL` 警告を出しエラー終了する。
  - C1 `decode.sv`: `funct7` のうち `inst[30]` しか使わないため `[6, 4:0]` が未使用警告
  - C1 `lsu.sv`: `shifted_rdata`（32bit）の下位16bitしか使わないため `[31:16]` が未使用警告
  - G1 `execute.sv`: 33bit × 33bit の乗算結果（66bit）のうち上位2bit `[65:64]` が未使用警告
- **対策:** `lint_off` で警告を握り潰すのではなく、最初から必要ビット幅だけを扱う記述（`funct7_b5 = inst[30]`、`16'(dmem_rdata >> ...)`、`64'(mul_a * mul_b)`）に整理して警告ゼロを維持した。

#### Verilator `--Mdir` と相対パスの落とし穴
- **現象:** `Makefile` で `verilator --Mdir build/obj_dir ... verif/sim_main.cpp` と指定したところ、生成された `Vtop.mk` が `build/obj_dir` 内で `make` されるため、`verif/sim_main.cpp` が見つからず失敗した。
- **対策:** `$(abspath verif/sim_main.cpp)` および `-o $(abspath $(BUILD_DIR))/Vtop_c1` のように絶対パスを渡すことで解決した。

#### 33bit符号拡張による統一乗算器（G1 `execute.sv`）
- `MUL` / `MULH` / `MULHSU` / `MULHU` の4命令を別々の乗算器にすると回路が冗長になるため、入力オペランドを33bitに拡張して単一の符号付き乗算 `$signed(mul_a) * $signed(mul_b)` に統一した。
  - `MUL / MULH`: 両方符号拡張（`{op[31], op}`）
  - `MULHSU`: `op_a` は符号拡張、`op_b` はゼロ拡張（`{1'b0, op_b}`）
  - `MULHU`: 両方ゼロ拡張

---

### 4. 検証・コミットログ照合編

#### 初回実行で実際に起きた「ロード命令時の `mem_addr` 不一致」
- **現象:** C1を初めて動かしたとき、64KBのDMEMダンプは完全一致したにもかかわらず、`diff_commits.py` が21行目のロード命令（`lw`）で不一致を報告した。
- **原因:** `golden_sim.py` はストア命令以外の `mem_addr` を `0x00000000` にしていたのに対し、`sim_main.cpp` はRTLの `dmem_addr`（ロード先のアドレス `0x80000010`）をそのままログ出力していた。
- **対策:** コミットログの仕様を「`mem_addr` / `mem_wdata` はストア時（`mem_wstrb != 0`）のみ出力し、それ以外は `0` に正規化する」に統一した。こうした細部の仕様ズレが1発で露呈する点でも、1命令ごとのコミットログ比較は非常に有効だった。

#### C1を壊さずにG1へ進むための共通ヘッダ切り出し
- `sim_main.cpp` を直接改造するとC1の動作を壊す恐れがあるため、ELF32の `PT_LOAD` ロード処理（`p_memsz - p_filesz` のゼロクリア含む）と境界外チェック関数を `verif/sim_common.hpp` へ切り出し、G1専用の `verif/sim_main_g1.cpp` を新設した。

---

## G2（分岐発散と自律再収束）構築時の記録

### 1. `-mno-relax` 下での `call` 命令展開と `call_depth` 追跡の罠（最大の学び）
- **現象:** 当初 `call_depth` の Call 判定を「`JAL (rd=x1)` または `JALR (rd=x1 && rs1 != x1)`」と定義して実行したところ、`00_add_scalar` の最初の関数リターン（`clamp_add` の `ret`）で即座に **`call_depth` アンダーフロー** を起こした。
- **原因:** `-mno-relax` が付いた状態で RISC-V GCC / GNU Assembler が `call func` を展開すると、`jal ra, func` ではなく **`auipc ra, 0; jalr ra, offset(ra)`**（つまり **`rd == x1 && rs1 == x1`**）が生成される。`rs1 != x1` で弾いてしまうと通常の直接関数呼び出しがすべて Call としてカウントされなかった。
- **対策:** Call 判定を **`(jal && rd == 5'd1) || (jalr && rd == 5'd1)`**（`rs1` の値に関わらず `rd == x1` なら Call）に修正したことで、直接呼び出しも関数ポインタ経由の間接呼び出しもすべて正しく `call_depth` が追跡できるようになった。

### 2. 非アクティブレーンの OOB（範囲外アクセス）抑止
- **ポイント:** 分岐発散で `active_mask[t] == 0` になったレーンのレジスタに `NULL (0)` や不正ポインタ（`0xDEADBEEF`）が入っていても、`lsu.sv` から `dmem_re[t]`（`active_mask[t] && mem_read`）を独立出力し、C++テストハーネス側で `dmem_re[t] == 1` のレーンのみメモリ読み出しと OOB 判定を行うことで誤爆を防いでいる。
- **テスト設計の注意点:** テストカーネル側でポインタ配列の読み出し（`ptrs[tid]`）を `if (tid < 2)` の**内側**に書くと、非アクティブレーンのレジスタに不正ポインタが入らずゲート機能の本質的テストにならない。`volatile uint32_t *p = ptrs[tid];` を**分岐の前**で全レーンに読ませておくことで初めて意味のある検証になる。

### 3. GCC最適化フラグと Min-PC 再収束効率の劇的な差（`02_relu_div` 実測）
- **背景:** Min-PC 再収束は「合流地点が元の構造どおり後ろ（高アドレス）にまとまっていること」を前提としている。`-O2` のブロック並べ替え（`-freorder-blocks`）やジャンプスレッディング（`-fthread-jumps`）が効くと、else 側ブロックが `ret` より後ろに飛ばされ、最小 PC 優先の選択で先に進んだスレッドが最後まで走り切ってしまい、途中で再収束（`1111`）しなくなる。
- **結論:** ハードウェア自律再収束（Min-PC方式）では、`-fno-reorder-blocks -fno-thread-jumps` を `CFLAGS_G2` のデフォルトに採用した。これにより各分岐後に `1111` へ正しく再収束し、SIMD利用率も大幅に向上する。
