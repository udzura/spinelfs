# spinelfs 開発メモ

spinelfs では、**Ruby が FUSE の受信と応答のタイミングを決められる**ことを確認しました。
[統合テスト](../test/integration.py)では、プロセス A が `/hello` を読む途中で Ruby の READ ハンドラを待機させます。
この待機を解除する前に、別プロセス B が `/world` を最後まで読めることが、今後も維持したい性質です。

## 基本的な利用技術

| 技術 | 用途とコードの入口 |
| --- | --- |
| Spinel | Ruby をネイティブ実行ファイルにコンパイルする。`spin build` は [spin.toml](../spin.toml) の `sources` にある C コードもリンクする。 |
| Linux FUSE と libfuse 3 | Low-level API を使う。`lookup` で親 inode と名前から子 inode を返し、その後の `getattr` や `read` は inode で対象を識別する。 |
| Spinel FFI | [fuse.rb](../fuse.rb) の `ffi_func` で Ruby から C を呼び、`ffi_callback` で C から Ruby の `dispatch` に戻る。 |
| Spinel の IO と Thread | [bin/spinelfs.rb](../bin/spinelfs.rb) で FD の待機、キューへの投入、応答するスレッドの起動と終了を扱う。 |
| Python 3 と Linux の標準コマンド | [Makefile](../Makefile) の `make test` から実マウントし、別プロセスの `cat`、`ls`、`stat`、`os.pread` で動作を確認する。 |

検証時は Ubuntu 26.04.1 LTS（aarch64）の隔離 VM で、Spinel `8aad76f4` と libfuse 3.18.2 を使用しました。
[ビルド手順とリビジョン](../README.md#ビルド)を起点に、Spinel 更新時は [FFI](https://github.com/matz/spinel/blob/8aad76f4e3852079d09d818bd2c99af711e49a78/docs/FFI.md) と [Thread](https://github.com/matz/spinel/blob/8aad76f4e3852079d09d818bd2c99af711e49a78/docs/thread.md) の変更を確認します。

## 今採用しているアーキテクチャ

### `/hello` の READ を追う

起動時に `run` が [shim.c](../shim.c) の `sf_session_new` を通して `fuse_lowlevel_ops` を登録し、`ro` でマウントします。
`serve` は `fuse_session_fd` が返した FD を `IO.for_fd(..., autoclose: false)` で包み、ノンブロッキングに設定します。セッション FD の所有者は libfuse です。
コールバックは C の静的変数 `dispatch`、キューは Ruby のグローバル変数に保持するため、現在は 1 プロセス 1 セッションです。

```text
受信側の Ruby                           応答側の Ruby（Thread 2 本）
  receive
    io.wait_readable(0.1)
    fuse_session_receive_buf
    fuse_session_process_buf
      └─ read_cb（C）
           └─ dispatch（Ruby）
                └─ $jobs.push(request) ──→ $jobs.pop
  次の受信へ                                 Request#serve → handle → read
                                              └─ fuse_reply_buf
```

- **受信** — `wait_readable` で Spinel のスケジューラに待機を任せます。読み取り可能になった後も `EAGAIN` や `EINTR` なら待ち直します。`fuse_session_loop` と `fuse_session_loop_mt` は呼びません。
- **引き渡し** — `fuse_session_process_buf` を呼んだスレッド上でコールバックが同期的に走ります。C は操作ごとに異なる引数を `dispatch(op, req, ino, name, flags, size, offset)` に揃えます。外部の pthread から Ruby に入る経路はありません。
- **応答** — [Request#read](../request.rb) は inode 2 の文字列から `byteslice(offset, size)` で要求範囲を切り出し、EOF 以降は空文字列を返します。応答順は受信順と異なっても、個々の `fuse_req_t` で対応が付きます。

### Ruby と C の境界

ファイル名、inode、モード、内容、errno、キャッシュ方針は Ruby が決めます。
例えば `open` で Ruby が指定した `direct_io=1` を、C の `sf_reply_open` が `struct fuse_file_info` のビットフィールドに設定します。
同様に `sf_reply_stat` は属性用の構造体を組み立て、`sf_add_direntry` はディレクトリエントリをバッファに詰めます。
構造体が不要な `fuse_reply_buf`、`fuse_reply_err`、`fuse_reply_none` は Ruby から直接呼びます。

| 対象 | 寿命と所有者 |
| --- | --- |
| `fuse_buf` | 受信側が 1 個を再利用し、受信ループを抜けた時点で解放する。ワーカーはこのバッファを参照しない。 |
| 名前と `fuse_file_info` | 名前は Spinel の `:str` コールバックがコピーする。`open_cb` は `fi->flags` だけを値で渡す。 |
| `Request` | キューが Ruby オブジェクトを保持し、取り出したワーカー 1 本が処理する。`@replied` はそのワーカーだけが変更する。 |
| `fuse_req_t` | libfuse が管理する GC 対象外のハンドル。`Request#take` が応答直前に使用済みにする。応答が失敗しても再送しない。 |

応答前の `StandardError` には `EIO` を返します。`forget` は `fuse_reply_none` で完了します。
固定 inode はセッション終了まで存在するため、現在は `nlookup` を記録していません。

### 並行処理と停止

Ruby の処理スレッドは常に 2 本です。`SPINEL_WORKERS` はメインを含む OS ワーカー数を指定します。
検証時は `1` で両 READ が同じ Linux TID、`3` で異なる TID になりました。複数コアでの CPU 処理の同時実行は未計測です。

待機を伴う処理を追加するときは、OS ワーカーがほかの Ruby スレッドを実行できるかを確認します。
検証した Spinel では、FFI の `blocking: true` は呼び出した OS ワーカーを占有し、`offload: true` は通常の `ffi_callback` と併用できません。

`$jobs` は最大 32 件の `SizedQueue` です。満杯になると `dispatch` が空きを待ち、その間は次の要求を受信しません。
INT / TERM では停止通知用の `$stop` だけを閉じます。受信中に `$jobs` を閉じると、コールバックが受け取った要求を投入できなくなるためです。
受信側は FD の待機が 100 ms でタイムアウトすると停止を再確認します。この上限はキューへの投入待ちやワーカーの処理には適用されません。
テスト用ゲートで待つ READ は自分でも `$stop` を確認し、停止時には `EINTR` を返します。
受信が終わってから `$jobs` を閉じ、残りを処理し、両スレッドを `join` してからアンマウントとセッション破棄に進みます。

## 今後の展望

利用者向け API の設計案とコード例は [The spinelfs Ruby API](ruby-api.md)（英語）にまとめています。

次の一歩として、読み取り専用のまま **3 個目のファイルを追加する実験** が考えられます。
今は `Request#contents` が `HELLO` 以外に一律で `/world` の内容を返し、名前や inode の判定も `lookup`、`readdir`、`handle` に分散しています。
まずファイル名・inode・内容を Ruby の 1 か所に集め、`shim.c` と受信ループを変えずに、一覧・属性・部分読みが一致することを確かめます。
別の FS を試す段階で、このデータを扱う部分を `Request` から切り出し、応答の寿命管理を共通で使えるか検証します。

その先の検証候補は以下のとおりです。実装順は未定です。

| 試したいこと | 最初に確認すること |
| --- | --- |
| 実際の I/O を待つ FS | 一方の READ がパイプなどの入力を待つ間に、`SPINEL_WORKERS=1` でも別の READ が完了し、停止時に待機を解除できるか。 |
| キュー飽和時の終了 | 両ワーカーを止め、キューが満杯になったことを観測してから TERM を送る。投入待ちの要求を含め、受理した要求が一度ずつ完了するか。 |
| 動的な inode | `forget` の `nlookup` と、開いているファイルの寿命を別々に管理する。複数ワーカーで共有する表の更新を同期し、参照中の inode を再利用しないか。 |
| 書き込み対応 | 現在は `ro` マウントで、`write_cb` が呼ばれてもデータを渡さず Ruby が `EROFS` を返す。NUL を含むデータをコールバック内で指定バイト数だけコピーしてキューに渡せるか。 |

変更後は [README の手順](../README.md#並行性の再現)で `make test` を実行します。
並行性の判定では、A のゲートを開く前に B の **READ 到達記録とクライアントの正常終了の両方** を確認します。
キャッシュ方針を変更するときも、この条件を残すとカーネルキャッシュだけで成功するケースを検出できます。
