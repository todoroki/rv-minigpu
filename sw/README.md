# sw/ — デバイス側ソフトウェア基盤・カーネル群

全ステージ（C1〜C3, G1〜G7）で共通して使用するソフトウェア環境とテストカーネルを配置します。
コンパイラの改造は一切行わず、標準の **`riscv32-unknown-elf-gcc`** でC言語カーネルをビルドします。

---

## ディレクトリ構成

```text
sw/
├── README.md
├── common/
│   ├── link.ld             # メモリマップ配置 (.text: 0x0, Shared: 0x1000_0000, Local: 0x2000_0000, Global: 0x8000_0000)
│   ├── crt0.S              # csrrでtid取得 → sp設定 → main()呼出 → EXIT発行 (.data/.bss初期化はローダ側で実施)
│   └── tiny_gpu.h          # tid/wid取得マクロ、BAR.SYNC / EXIT インラインアセンブリマクロ
└── kernels/
    ├── 00_add_scalar/      # C1〜C3用：基本演算・分岐・ループ
    ├── 01_vecadd/          # G1用：4レーン並列ベクトル加算
    ├── 02_relu_div/        # G2用：if-else・関数呼び出しを含む分岐発散テスト
    ├── 03_mem_stream/      # G3〜G4用：高遅延メモリ隠蔽の比較ベンチマーク
    ├── 04_coalesce_bench/  # G5用：連続アクセス vs ストライドアクセス比較
    └── 05_matmul_tiled/    # G6〜G7用：Shared Memory＋BAR.SYNCを使ったタイル化行列積
```

---

## メモリマップ仕様

| 領域 | ベースアドレス | 内容 |
| :--- | :--- | :--- |
| `.text` | `0x0000_0000` | 命令コード |
| `Shared Memory` | `0x1000_0000` | ブロック内共有スクラッチパッド（G6以降） |
| `Local Memory` | `0x2000_0000` | スレッド固有スタック・スピル領域（G5以降はインターリーブ配置） |
| `Global Memory` | `0x8000_0000` | `.rodata`, `.data`, `.bss`, 入出力バッファ |

---

## ビルド方法

C1〜C3（`RV32I`）および G1以降（`RV32I + Zmmul + Zicsr`）で以下のように標準GCCを呼び出します（`Makefile` 内で自動実行されます）。

```bash
# C1〜C3 (純粋なRV32I)
riscv64-unknown-elf-gcc -march=rv32i -mabi=ilp32 -O2 -mno-save-restore -mno-relax \
  -fno-builtin -ffreestanding -nostdlib -Isw/common \
  -T sw/common/link.ld sw/common/crt0.S sw/kernels/00_add_scalar/main.c \
  -o build/c1_00_add_scalar.elf

# G1以降 (Zmmul + Zicsr + GPU_SIMT有効化)
riscv64-unknown-elf-gcc -march=rv32i_zmmul_zicsr -mabi=ilp32 -O2 -mno-save-restore -mno-relax \
  -fno-builtin -ffreestanding -nostdlib -DGPU_SIMT -Isw/common \
  -T sw/common/link.ld sw/common/crt0.S sw/kernels/01_vecadd/main.c \
  -o build/g1_01_vecadd.elf
```

※ `-mno-save-restore`、`-mno-relax`、`-fno-builtin`、`-ffreestanding` により、未初期化の `gp` 参照や暗黙のライブラリヘルパ呼び出しを防ぎます。
