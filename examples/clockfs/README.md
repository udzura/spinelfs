# ClockFS

ファイルを開いた瞬間の UTC 時刻を読める、読み取り専用のファイルシステムです。
同じファイルを途中まで読んでから数秒待っても、続きは最初に開いた時刻のままです。
開き直すと新しい時刻を取得できます。

```text
/
├── README
└── utc/
    ├── date        2026-12-29
    ├── time        12:02:32
    └── timestamp   2026-12-29T12:02:32Z
```

[spin.toml](spin.toml) でリポジトリのルートをパス依存にしています。
[clockfs.rb](clockfs.rb) の `ClockFile#open` は `Time.now.utc` を一度だけ評価し、
整形した文字列を `SpinelFS::StringHandle` に渡します。部分読みと EOF の処理はこのハンドルが担当します。
[bin/clockfs.rb](bin/clockfs.rb) がツリーをマウントします。

## macOS から unspin で試す

以下はすべて `examples/clockfs` で実行します。検証環境は Apple Silicon、
unspin 0.3.3、Zig 0.17.1、[Spinel `91d86d4aab`](https://github.com/matz/spinel/tree/91d86d4aab29630a6c7a0c335f6cff8228d74892) です。
`spin pack` がランタイムの C ソースも必要とするため、ビルド済みの Spinel ソースツリーの
`bin` を PATH の先頭に置きます。

```sh
# このリポジトリと matz/spinel が同じ ghq ルートにある場合
export PATH="$(cd ../../../../matz/spinel/bin && pwd):$PATH"
./script/build-alpine

UNSPIN=/opt/homebrew/bin/unspin
"$UNSPIN" validate
"$UNSPIN" ps --json
"$UNSPIN" up --name clockfs-check --quiet
"$UNSPIN" exec --target clockfs-check -i -- sh -eu < test/mount.sh
```

[ビルドスクリプト](script/build-alpine) はホストで Alpine 3.24 の FUSE パッケージを取得し、
SHA-256 を照合してから Zig で AArch64 Linux 向けにビルドします。並列数は既定で 2 です。
[Unfile](Unfile) は `build/guest` だけを読み取り専用で共有し、ゲスト起動時に
FUSE 3.18.3 と `clockfs` をインストールします。ゲストのネットワークと永続ディスクは不要です。

[動作確認スクリプト](test/mount.sh) はゲストの一般ユーザーでマウントし、
`timestamp` を日付と時刻に分けて 2 秒間隔で読みます。開き直した結果と比較してからアンマウントします。

```text
Same open    2026-12-29T12:02:32Z
Fresh open   2026-12-29T12:02:34Z
```

自分で操作するには `"$UNSPIN" console --target clockfs-check` でゲストに入り、次を実行します。

```sh
mkdir -p /tmp/clock
SPINEL_WORKERS=1 clockfs /tmp/clock &
pid=$!
until grep -q ' /tmp/clock fuse ' /proc/mounts; do
  kill -0 "$pid" || break
  sleep 0.1
done
ls -li /tmp/clock/utc
cat /tmp/clock/utc/timestamp
sleep 2
cat /tmp/clock/utc/timestamp
fusermount3 -u /tmp/clock
wait "$pid"
rmdir /tmp/clock
exit
```

確認後はホストから停止します。ソース変更後は再ビルドしてからゲストを起動し直します。

```sh
"$UNSPIN" halt --target clockfs-check
"$UNSPIN" ps --json
```

## Linux で直接ビルドする

[spinelfs のビルド環境](../../README.md#ビルド)で、サンプルのディレクトリから実行します。

```sh
spin build
PATH="$PWD/build/bin:$PATH" sh test/mount.sh
```

マウントせずにファイルとハンドルの振る舞いだけを確認することもできます。

```sh
ruby -I. -I../.. test/clock.rb
spinel -I. -I../.. -E test/clock.rb
```
