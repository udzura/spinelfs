# GCSFS

`gcsfsrb` は公開 GCS バケットの一部を読み取り専用でマウントするコマンドです。
一覧取得とオブジェクトの読み取りを匿名で許可しているバケットを使います。
`gcloud`、Application Default Credentials、サービスアカウントの鍵は使いません。

`gs://cloud-samples-data/storage/` をマウントすると、次のように操作できます。

```console
$ ls /tmp/gcs
bucket-lock     static-hosting  transformations
$ cat /tmp/gcs/static-hosting/index.html
<html><body>hello there</body></html>
$ dd if=/tmp/gcs/static-hosting/index.html bs=12 skip=1 count=1 2>/dev/null
hello there<
```

## macOS から unspin で試す

以下は `examples/gcsfs` で実行します。検証環境は Apple Silicon、unspin 0.3.3、
Zig 0.17.1、CRuby 4.0.9、[Spinel 91d86d4aab](https://github.com/matz/spinel/tree/91d86d4aab29630a6c7a0c335f6cff8228d74892) です。
ビルド済みの Spinel ソースツリーの `bin` を PATH の先頭に置きます。

```sh
# このリポジトリと matz/spinel が同じ ghq ルートにある場合
export PATH="$(cd ../../../../matz/spinel/bin && pwd):$PATH"
./script/build-alpine

UNSPIN=/opt/homebrew/bin/unspin
"$UNSPIN" validate
"$UNSPIN" ps --json
"$UNSPIN" up --name gcsfs-check --quiet
./script/test-unspin gcsfs-check
```

[ビルドスクリプト](../script/build-alpine) は Alpine 3.24 の FUSE と OpenSSL のパッケージを
取得し、SHA-256 を照合してから Zig で AArch64 Linux 向けにビルドします。並列数は既定で 2 です。
[Unfile](Unfile) は `build/guest` だけを読み取り専用で共有します。

[テスト](script/test-unspin) はホストで [Ruby エージェント](script/agent) を起動し、
ゲストで [実マウントテスト](test/mount.sh) を実行します。ディレクトリ一覧、HTML と Avro の読み取り、
途中からの読み取り、EOF、存在しないファイル、書き込み拒否を確認してアンマウントします。
公開データが変更された場合は、期待する内容やサイズの見直しが必要です。

### 手で試す

ホスト側の別の端末で `examples/gcsfs` に移動し、次を実行します。

```sh
/opt/homebrew/bin/unspin console --target gcsfs-check
```

ゲストのシェルでマウントします。

```sh
mkdir -p /tmp/gcs
SPINEL_WORKERS=1 gcsfsrb --agent gs://cloud-samples-data/storage/ /tmp/gcs &
pid=$!
```

60 秒以内にホストの元の端末からエージェントを接続します。

```sh
ruby script/agent gcsfs-check
```

ゲストで冒頭の `ls` や `cat` を試します。作業後はゲストで次を実行します。
アンマウントするとホストのエージェントも終了します。

```sh
fusermount3 -u /tmp/gcs
wait "$pid"
rmdir /tmp/gcs
exit
```

最後にホストでゲストを停止します。

```sh
"$UNSPIN" halt --target gcsfs-check
"$UNSPIN" ps --json
```

### 通信経路

ゲスト上で TLS を処理するとエミュレーションの負荷が大きいため、
`--agent` ではホストの CRuby が証明書を検証して `storage.googleapis.com:443` へ接続します。
ゲストから外向きの TCP 接続は許可していません。ホスト側から unspin が割り当てた
`127.0.0.1` のポートに接続すると、ゲストの [AgentBucket](gcsfs/agent_bucket.rb) に届きます。

この接続で一覧取得と範囲読みの要求を 1 件ずつ処理します。エージェントは任意の URL や
HTTP ヘッダーを受け取りません。ゲストとの区間は平文で認証もないため、信頼できる
ローカルの unspin 環境専用です。エージェントが切断された場合はマウントし直します。

## Linux で直接接続する

[spinelfs のビルド環境](../../README.md#ビルド)に OpenSSL の開発用パッケージと CA 証明書を追加し、
上記の Spinel を使います。`--agent` を省くと Spinel の `Net::HTTP` が直接 HTTPS で接続します。

```sh
spin build
mkdir -p /tmp/gcs
SPINEL_WORKERS=1 ./build/bin/gcsfsrb gs://cloud-samples-data/storage/ /tmp/gcs
# 別の端末で fusermount3 -u /tmp/gcs
```

## Ruby 側の仕組みと制約

- [bin/gcsfsrb.rb](bin/gcsfsrb.rb) は `gs://BUCKET[/PREFIX/]` を受け取ります。
  `storage` と `storage/` はどちらも `storage/` 以下を指します。
- [Bucket](gcsfs/bucket.rb) が [Objects.list](https://docs.cloud.google.com/storage/docs/json_api/v1/objects/list)
  をページごとに呼び、[GCSFS.root](gcsfs.rb) が名前を `/` で分けてディレクトリを作ります。
  末尾が `/` の空オブジェクトはディレクトリとして扱います。
  ファイルとディレクトリが同名になる場合や、空要素、`.`、`..` を含むパスは拒否します。
- 一覧はマウント時にメモリ上に構築します。10,000 件を超えたらプレフィックスを絞ってください。
  追加や更新を反映するには再マウントが必要です。
- `ObjectFile#pread(length, offset)` は一覧取得時の世代を指定して
  [Objects.get](https://docs.cloud.google.com/storage/docs/json_api/v1/objects/get) に
  `Range` を送ります。[gzip の展開](https://docs.cloud.google.com/storage/docs/transcoding)を避け、
  `206`、`Content-Range`、受け取ったバイト数を確認します。世代が削除されると読み取りは失敗します。
  本文のキャッシュや先読みはありません。

ネットワークや FUSE を使わずに、ページ送りやパスの検証、範囲読みをテストできます。

```sh
ruby -I. -I../.. test/bucket.rb
spinel -I. -I../.. -E test/bucket.rb
```
