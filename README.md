# spinelfs

Spinel でコンパイルした Ruby から libfuse 3 の Low-level API を使う、Linux 向けの実験です。
Ruby がセッション FD を待ち、リクエストを受信し、2 本の Ruby `Thread` に応答を任せます。

**OS ワーカーが 1 本でも、`/hello` の READ を保留したまま、別プロセスが `/world` を最後まで読めること**を
[統合テスト](test/integration.py)で確認します。

## Ruby API

`Directory` に名前とノードを登録し、ルートディレクトリを `SpinelFS.mount` に渡します。
[サンプル](bin/spinelfs.rb)からテスト用の待機処理を省くと、次のようになります。

```ruby
require "spinelfs"

root = SpinelFS::Directory.new
root["hello"] = SpinelFS::StringFile.new("Hello from Spinel!\n")
root["world"] = SpinelFS::StringFile.new("World from Spinel!\n")
SpinelFS.mount(root, at: ARGV.fetch(0))
```

| パス | inode | モード | 内容 |
| --- | ---: | --- | --- |
| `/` | 1 | `0555` | ディレクトリ |
| `/hello` | 2 | `0444` | `Hello from Spinel!\n` |
| `/world` | 3 | `0444` | `World from Spinel!\n` |

独自のファイルは `SpinelFS::File` を継承し、`size` と `pread(length, offset)` を実装します。
開くたびに異なる状態を持たせる場合は、`open(flags)` で専用の `Handle` を返します。
コード例は [The spinelfs Ruby API](docs/ruby-api.md)（英語）、内部の処理の流れは[開発メモ](docs/development.md)を参照してください。

`root["latest"] = SpinelFS::Symlink.new("hello")` でシンボリックリンクも登録できます。
リンク先はパス文字列で指定し、解決はカーネルに任せます。

[ClockFS](examples/clockfs/README.md) は spinelfs をパス依存で使うサンプルプロジェクトです。
ファイルを開いた瞬間の UTC 時刻を保持する仕組みを、unspin の Alpine ゲストで試せます。

[GCSFS](examples/gcsfs/README.md) の `gcsfsrb` コマンドは公開 GCS バケットを匿名でマウントします。
`File#pread` で必要な範囲だけを取得し、unspin ではホスト側の Ruby エージェントに TLS 通信を任せます。

### 書き込みとリンク

```ruby
require "spinelfs"

root = SpinelFS::MemoryDirectory.new
root["memo"] = SpinelFS::MemoryFile.new("hello\n")
root["copy"] = root["memo"]                 # 同じ inode を参照するハードリンク
root["latest"] = SpinelFS::Symlink.new("memo")
root["events"] = SpinelFS::FIFO.new

SpinelFS.mount(root, at: ARGV.fetch(0), read_only: false)
```

`File#open(flags)` は読み取り時にも `SpinelFS::OpenFlags` を受け取ります。
`flags.writable?` で書き込み用のハンドルを選べます。既存の引数なしの
`def open` は `def open(flags)` に変更してください。
[マウント用のテスト例](test/fixtures/writable.rb)にはカスタムハンドル、FIFO、
UNIX ソケット、キャラクタデバイス、ブロックデバイスの例があります。
デバイスは `nodev` でマウントし、種別とデバイス番号を公開します。

## ビルド

検証にはホストのディレクトリを共有しない Lima VM を使いました。
Ubuntu 26.04.1 LTS、Linux 7.0.0-38-generic aarch64、3 vCPU、GCC 15.2.0、glibc 2.43、
libfuse **3.18.2**、[Spinel `8aad76f4e3852079d09d818bd2c99af711e49a78`](https://github.com/matz/spinel/tree/8aad76f4e3852079d09d818bd2c99af711e49a78) で確認しました。

以下は隔離した Ubuntu VM 内で実行します。一般ユーザーで `/dev/fuse` を読み書きでき、
`fusermount3` によるマウントが許可されている環境が必要です。
権限のないコンテナなどでは、FUSE が使える VM に切り替えてください。

```sh
sudo apt-get update
sudo apt-get install -y git curl build-essential ruby pkg-config libfuse3-dev fuse3 \
  zlib1g-dev libgmp-dev libffi-dev python3
ls -l /dev/fuse
pkg-config --modversion fuse3

# 空の作業ディレクトリから開始。Ruby は Spinel のビルド時に使用する。
git init spinel
git -C spinel fetch --depth 1 https://github.com/matz/spinel.git \
  8aad76f4e3852079d09d818bd2c99af711e49a78
git -C spinel checkout --detach FETCH_HEAD
make -C spinel deps
make -C spinel -j3
export PATH="$PWD/spinel/bin:$PATH"
spinel --version

git clone https://github.com/udzura/spinelfs.git
cd spinelfs
spin build
```

`spin build` は [spin.toml](spin.toml) に指定した [shim.c](shim.c) もコンパイルし、
`build/bin/spinelfs` を生成します。

## マウントとアンマウント

マウント先には空のディレクトリを使います。サーバーはフォアグラウンドで動きます。

```sh
# 端末 A
mkdir -p /tmp/spinelfs-mnt
SPINEL_WORKERS=1 ./build/bin/spinelfs /tmp/spinelfs-mnt
```

```sh
# 同じ VM の端末 B
ls -lai /tmp/spinelfs-mnt
cat /tmp/spinelfs-mnt/hello /tmp/spinelfs-mnt/world
stat /tmp/spinelfs-mnt/hello
fusermount3 -u /tmp/spinelfs-mnt
rmdir /tmp/spinelfs-mnt
```

外部からアンマウントすると端末 A のプロセスも終了します。
サーバー側からは Ctrl-C または SIGTERM で停止できます。

## 並行性の再現

```sh
make unit   # マウントせず、Ruby と Spinel で単体テスト
make test   # ビルド、make unit、make fixture の後、SPINEL_WORKERS=1 と 3 で統合テスト

# 統合テストを片方ずつ実行する場合
make build fixture
SPINEL_WORKERS=1 python3 test/integration.py
SPINEL_WORKERS=3 python3 test/integration.py

# GC の頻度を上げてポインタの受け渡しも確認する場合
SPINEL_GC_STRESS=2 SPINEL_WORKERS=3 python3 test/integration.py
```

テストごとに新しくマウントし、`open` で `direct_io=1` を返してページキャッシュを迂回します。
テスト専用の `SPINELFS_GATE` はマウントの外にある一時ディレクトリです。

1. プロセス A が `cat hello` を開始します。Ruby の READ が `hello.entered` に Linux の TID を記録し、`release` ファイルを待ちます。
2. テストがその記録を確認してからプロセス B で `cat world` を開始します。`world.entered` の生成、B の全出力と正常終了、A がまだ 1 バイトも返さずに待っていることを確認します。
3. テストが `release` を作り、A の全出力と正常終了を確認します。待機の長さで成否を判断する箇所はありません。

各待機の上限は 10 秒です。失敗時にもゲートを開き、子プロセスを回収し、残ったマウントを解除します。
通常のアンマウントに加え、再マウントして READ を止めたまま SIGTERM を送るケースも試します。

`ls`、`stat`、`cat`、`pread` の途中読み・末尾を越す読み・EOF、
存在しないファイルの `ENOENT`、書き込み用オープンと新規作成の `EROFS` も確認します。

`make fixture` は[テスト用のファイルシステム](test/fixtures/mount.rb)を `build/bin/fixture` にビルドします。
統合テストではこれを別途マウントし、512 件のディレクトリエントリの分割読み出し、バイナリデータの読み出し、例外から errno への変換を確認します。
同じファイルを 2 回開き、それぞれが開いたときの内容を読めること、両ハンドルの `close` が呼ばれることも確認します。

### 確認結果

| `SPINEL_WORKERS` | A と B の READ | 観測したこと |
| ---: | --- | --- |
| 1 | 同じ TID | A が待機中に同じ OS スレッドで B が完了した |
| 3 | 異なる TID | 別々の OS スレッドがそれぞれの READ を処理した |

両設定で各 12 回連続で成功し、`SPINEL_GC_STRESS=2` でも成功しました。
初期プロトタイプでは、比較のため一時的に Ruby の処理スレッドを 1 本に減らすと、B は READ に到達できずタイムアウトしました。
このテストで示せるのは待機中の並行処理と OS スレッドの割り当てです。複数コアで CPU 処理が同時に進むかは未計測です。

## 実装と寿命の管理

- [Session](spinelfs/session.rb) が `fuse_session_new` のラッパー、`fuse_session_mount`、`fuse_session_fd` を順に呼びます。FD は `IO.for_fd(..., autoclose: false)` で監視し、`O_NONBLOCK` を設定します。`wait_readable(0.1)` で Spinel のスケジューラに待機を任せ、readable のときだけ `fuse_session_receive_buf` と `fuse_session_process_buf` を呼びます。`EAGAIN` と `EINTR` は再試行します。
- [InodeTable と HandleTable](spinelfs/tables.rb) が[ノードとハンドル](spinelfs/model.rb)を保持します。inode 番号はノードの登録時に割り当てます。`open` / `opendir` ごとに発行した ID を `fi->fh` に設定し、`release` / `releasedir` でハンドルを解放します。
- [fuse.rb](fuse.rb) が FFI 宣言、[shim.c](shim.c) がコールバック登録、構造体とバッファの操作を担当します。`fuse_session_loop` / `fuse_session_loop_mt` は使いません。コールバックは `process_buf` の呼び出し元で同期的に実行されます。`blocking: true` は呼び出した OS ワーカーを占有し、`offload: true` は通常の `ffi_callback` と併用できないため、どちらも使いません。
- 受信側だけが `fuse_buf` を再利用します。名前は Spinel の `:str` コールバックがコピーし、`fi->flags`、`fi->fh`、サイズ、オフセットは値で渡します。Ruby の `SizedQueue` が [Request](request.rb) とその文字列を保持します。上限の 32 件に達すると、空きができるまで送信側が待ちます。
- コールバックを越えて使う要求固有のポインタは `fuse_req_t` だけです。これは GC 管理外で、ワーカー 1 本が取り出し、`Request#take` を通して一度だけ応答します。応答が失敗しても再送しません。応答前の `SystemCallError` にはその errno、その他の `StandardError` には `EIO`、`forget` には `fuse_reply_none` を使います。
- INT / TERM は専用の `Queue` を閉じて停止を通知します。FD 待機は最長 100 ms で停止を再確認します。受信終了後にジョブキューを閉じ、残りの応答と両スレッドの `join` を済ませ、残ったハンドルを解放してからアンマウントし、セッションを破棄します。

## 範囲と未検証事項

64 ビット Linux、1 プロセス 1 セッションで動作します。既定は読み取り専用です。
`SpinelFS.mount(root, at: path, read_only: false)` で書き込みを有効にできます。
`SpinelFS::MemoryFile.new("hello")` は内容の上書き、追記、サイズ変更に対応します。
`MemoryDirectory` 内ではファイルやディレクトリを作成・移動・削除できます。
個々のリクエストの割り込み、長時間ブロックする外部 I/O、他の ABI や libfuse バージョンでの動作は未検証です。

## 参考

- libfuse の [Low-level API](https://libfuse.github.io/doxygen/fuse__lowlevel_8h.html)、[コールバックの契約](https://libfuse.github.io/doxygen/structfuse__lowlevel__ops.html)、[hello_ll.c](https://libfuse.github.io/doxygen/hello__ll_8c_source.html)
- 検証リビジョンの [Spinel FFI](https://github.com/matz/spinel/blob/8aad76f4e3852079d09d818bd2c99af711e49a78/docs/FFI.md)、[Thread](https://github.com/matz/spinel/blob/8aad76f4e3852079d09d818bd2c99af711e49a78/docs/thread.md)、[IO の待機処理](https://github.com/matz/spinel/blob/8aad76f4e3852079d09d818bd2c99af711e49a78/lib/sp_cold.c#L10769-L10778)
- 先行実装 [udzura/fusuma](https://github.com/udzura/fusuma)
