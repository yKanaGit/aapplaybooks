# 現行RHDPデモのトラブルシューティング

構築が止まったら `setup-demo.sh` が出力したPhaseと、失敗したコマンドやAAPのタスク名を記録します。原因を直して同じRHDPドメインで再開します。以下では、過去の検証や実装で確認できた事実と、新しい環境で同じ症状が出た場合に調べる候補を分けています。

## SSH鍵認証と引用符

- **確認済み。** 旧bootstrapでは公開鍵をリモートシェルへ渡すときの引用符処理に問題がありました。現行版は公開鍵をシェル用にエスケープし、登録後にBatchModeの接続で確認します。SatelliteのSSHは `ec2-user@satellite`、HTTPS APIは `admin` です。コミット `65cda51` と `44ff515` に修正があります。
- **初回RHDP試験で確認済み。** Bastionの `known_hosts` にはnode1〜3の鍵があり、`satellite` の鍵が未登録だったため、Phase 2のprobeが厳格な検証で停止しました。旧版でPhase 1完了済みの環境は、修正版の `--from 1` を対話端末から実行します。
- **確認する候補。** `No … host key is known` の場合、Phase 1で提示された指紋を信頼できるホストコンソールなどと照合します。例えばコンソール上でED25519鍵の指紋を確認するには `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` を使います。 `REMOTE HOST IDENTIFICATION HAS CHANGED` の場合は、払い出し先、名前解決、鍵更新の有無を管理者と確認し、既存の登録を変更する前に新しい指紋を照合します。SSH認証の失敗とsudo失敗は別に確認します。Macでは対応する秘密鍵とSSH Agent、Bastionでは内部ホストの公開鍵認証とパスワードなしのsudoを確認します。

## LightspeedのCVEメタデータとVMaaS

- **実RHDP試験で確認済み。** CVEマップのサービスが約2秒で正常終了した後、旧版の `systemctl is-active … || echo unknown` は `inactive` と `unknown` の2行を返しました。`is-active` が非アクティブ時に非ゼロで終了するためで、旧版は `inactive` と完全一致せず180秒後にタイムアウトしていました。現行版は `systemctl show -p ActiveState --value` で状態を読み、`inactive`・`Result=success`・`ExecMainStatus=0` が揃った時点で先に進みます。起動や状態取得のコマンドが失敗した場合は、その診断を表示して停止します。
- **確認済み。** CVEマップ取得は `iop-cvemap-download.service`、VMaaSは `iop-service-vuln-vmaas-sync.service` で確認します。VMaaSの完了は直近実行の `Result=success`、`ExecMainStatus=0`、`ActiveState=inactive` と、同じ実行のログにある `Fetched … CVEs from VMaaS`、`Finished syncing CVE metadata`、`VMaaS sync finished` で判定します。差分同期では取得リポジトリが0件でも成立します。過去にはreposcan実行中の429と、RHEL 8のreposcanでのPostgreSQLの `stack depth limit exceeded` が記録されています。後者はVMaaS成功ログの有無で判断します。コミット `1f5a3ed`、`eac47b9`、`7da9357` を参照してください。
- **確認する候補。** 同期が終わらない場合は、先行reposcanの進行状況、CVEマップ取得の終了状態、Satelliteからの名前解決・通信、Registry認証、IoPコンテナの稼働を確認します。サービスの `inactive` 表示だけでは成功かどうか判断できません。

Satellite上で状態を参照するコマンドです。直近実行の時刻とログを照合します。

```bash
sudo systemctl show iop-cvemap-download.service -p Result -p ExecMainStatus -p ActiveState
sudo systemctl show iop-service-vuln-vmaas-sync.service -p Result -p ExecMainStatus -p ActiveState -p ExecMainStartTimestamp
sudo journalctl -u iop-cvemap-download.service -n 60 --no-pager
sudo journalctl -u iop-service-vuln-vmaas-sync.service -n 100 --no-pager
```

同期が成功してInsights設定だけが残っている場合、`setup-lightspeed-simple.sh <設定> hosts` で導入・登録・アップロードをやり直せます。参照だけなら `verify` を使います。

旧版でCVEマップの完了待ちによりPhase 2が停止した場合は、修正版で同じドメインを指定して `setup-demo.sh --domain <RHDP_DOMAIN> --from 2` を実行します。稼働中のLightspeedを再利用し、CVEマップとVMaaSの同期から処理を進めます。サービス自体が失敗していた場合は、上記の `systemctl show` と `journalctl` で原因を解消してから再開します。

## Hammer JSONとErrata状態

- **確認済み。** Satellite 6.18.3ではHammerの出力形式とオプションに合わせた修正が必要でした。空配列は改行を含む場合があり、文字列比較では誤判定します。現行のセットアップはJSONの型と件数を検査し、Content View版は発行前後のIDの差分から決定します。コミット `f6278ad`、`7e39397`、`c3ece83` を参照してください。
- **確認する候補。** JSONパースエラーでは、Hammerの終了コードとエラー表示、対象SatelliteのCLIバージョン、組織と検索条件を確認します。APIのErrata確認では `/api/v2/hosts/<HOST_ID>/errata` と `include_applicable=true` を使うPlaybookを参照してください。 [Satellite API検証記録](docs/satellite-api-verification.md)
- **確認済み。** Applicableは対象ホストに関連するErrata、Installableはそのホストが現在のContent View・利用可能コンテンツで取得できるErrataの区別です。初期のQA／Prodでは対象がApplicableかつInstallableではない状態が期待値です。パッケージ情報の鮮度によりSatellite側の表示が実際のリポジトリ状態と合わない場合がありました。
- **確認する候補。** 対象ホストのContent View、ライフサイクル環境、RPMと更新対象リポジトリを照合し、`katello-host-tools` とアップロードの状態を確認します。参照は `setup-patch-demo.sh <設定> verify` で行います。管理者が再送信を判断した場合は該当ホストで `katello-enabled-repos-upload --force` と `katello-package-upload --force` を実行し、反映を待って再検証します。コマンドが未導入なら対象リポジトリとパッケージの導入状況を確認します。

## AAP API認証

- **確認済み。** 復元とセットアップスクリプトはController APIの `ping/` で経路を判定し、`me/` でOAuth認証を確認します。Gateway配下は `/api/controller/v2/`、AAP 2.4のController直結は `/api/v2/` です。方式の切り替えは先に試した経路が404だった場合です。
- **確認する候補。** 401なら払い出し先とトークン発行先の一致、期限・失効、入力内容を確認します。403なら `Write` スコープと、発行ユーザーの対象Organization、ProjectやTemplateの作成・更新、Workflow実行権限を確認します。HTTPSエラーなら名前解決、経路、証明書の信頼を確認します。AAP GUIでProject同期と必要なPlaybookの一覧も確認できます。 [トークン発行手順](SETUP-DEMO.md#2-aap-oauth-tokenを発行する)

## EDA起動とWebhook

- **確認済み。** AAP認証トークンはRulebookプロセスへ `EDA_CONTROLLER_TOKEN` として渡します。Satelliteからのイベント用Bearer Tokenは別途設定されます。`manage-rulebook.sh check` は管理対象のPIDがTCP 5000を待ち受けているかを確認します。コミット `8da390b` と `44ff515` を参照してください。
- **起動失敗の候補。** Bastionで `cd ~/eda-demo` の後、`./manage-rulebook.sh status`、`./manage-rulebook.sh check` と `ss -ltnp 'sport = :5000'` を確認します。別プロセスによるポート使用、Java 17、仮想環境、ルールブックとcollectionの配置、`credentials.env` の所有者と `600` 権限を調べます。詳細は `./manage-rulebook.sh logs` を参照し、共有前に認証情報やヘッダーが含まれていないことを確認します。
- **Webhook未着の候補。** Satellite GUIで `EDA-Content-View-Promote` が有効か、イベントが昇格成功か、宛先がSatelliteから到達できるBastion内部アドレスのTCP 5000にある `/endpoint` かを確認します。受信側が401を返す場合は、保存済みBearerの一致を設定検証で確認します。値の目視比較や再送は不要です。イベントを受信してもAAPが起動しない場合は、対象組織・Content ViewとQAだけへの昇格がルール条件に合うか、AAP認証・Workflow実行権限を確認します。すでにQAへ昇格済みの場合は昇格Jobがスキップされ、新規イベントは発生しません。

## Content Viewの反映遅延とリセット再開

- **確認済み。** 昇格タスクが成功した直後に版の詳細APIに環境割り当てが未反映だったケースと、環境リストが空の応答を受けたケースがありました。リセットでは対象の版IDを使って詳細APIを5秒間隔で再確認し、QAへの反映とDev／Prodの維持を検証します。過去の環境ではForeman TasksのAPIパスも修正しています。コミット `03b3992` と `3bafd82` を参照してください。
- **確認する候補。** 昇格Jobが途中で止まったら、同じ操作を繰り返す前にSatelliteのタスク状態とQAの現在の版、AAPで起動済みのWorkflowを確認します。応答が遅い場合とタスクが失敗した場合では調べる箇所が異なります。
- **リセットを再実行する。** ルールブックを停止したまま、未完了の昇格タスクがないこと、DevとProdの版、QAの配置、node1のRPMを確認します。AAPで `RHEL-Patch-Demo-Reset` の `reset_mode=dry-run` を実行し、原因を解消してから `reset_mode=reset` で再実行します。すでにQAがProdと同じ版なら昇格が省略され、node1が所定の旧RPMならダウングレードが省略されます。最終確認が成功してからルールブックを再起動します。 [リセット操作手順](DEMO-GUIDE.md#デモリセットと再実施)
