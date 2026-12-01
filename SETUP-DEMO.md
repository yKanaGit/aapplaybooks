# RHDPデモのセットアップ

標準手順はMacから `setup-demo.sh` を1回実行する方法です。実RHDPでは個別手順での構築とデモを確認済みです。統合スクリプトの初回実環境試験（`e44c7fc`）ではPhase 0・1が完了し、Phase 2でBastionのSatelliteホスト鍵が未登録のため停止しました。**内部SSH確認を追加した版はローカルで検証済みで、Phase 0〜7の実RHDPでの完走は未確認です。**

## 1. 前提条件

- 新規RHDP環境にSatellite 6.18.3、AAP 2.4〜2.6、RHEL 9のBastionがあること。Bastionの外部接続先は `ansible-1.<RHDP_DOMAIN>`、Satellite APIは `https://satellite.<RHDP_DOMAIN>` です。
- Satelliteに `Default Organization`、`Default Location`、ソースContent View `RHEL7`、`RHEL7_Dev`、`RHEL7_QA`、`RHEL7_Prod` があること。
- AAPに `Default` Organization、node1とnode2を含む `Workshop Inventory`、`Workshop Credential`、`Default execution environment` があること。AAPからGitHubのプロジェクトを同期できること。
- Bastionから `satellite`、`node1`、`node2`、`node3` に `ec2-user` で公開鍵認証でき、接続先でパスワードなしのsudoが使えること。未登録のホスト鍵がある場合は、初回確認用に対話端末と指紋を照合できる情報を用意します。
- MacにBash、Python 3.10以降、Git、OpenSSH、OpenSSL、jq、curl、SSH公開鍵があること。対応する秘密鍵はOpenSSHの既定設定かSSH Agentで使えるようにします。

| 接続・設定 | 既定値 |
| --- | --- |
| MacからBastionへのSSH | `student`、ポート `22`、`ansible-1.<RHDP_DOMAIN>` |
| BastionからSatelliteへのSSH | `ec2-user@satellite` |
| Satellite HTTPS API | `admin`、`https://satellite.<RHDP_DOMAIN>` |
| Insights Clientの導入先 | `node1 node2 node3` |
| Insights Clientの登録先 | `node1 node2` |
| Insights対象ホストのSSHユーザーと内部ドメイン | `ec2-user`、`example.com` |

個別スクリプトで同じ構成を使う場合の接続設定ひな型は [config/lightspeed.env.example](config/lightspeed.env.example) です。

## 2. AAP OAuth Tokenを発行する

1. 払い出されたAAP GUIに、対象組織でリソースを作成・更新し、Workflowを実行できるユーザーでログインします。
2. AAP 2.5／2.6では **Access Management → Users** で自分のユーザーを選び、**Tokens → Create token** を開きます。2.4ではControllerのユーザー詳細にある **Tokens** を開きます。
3. PATを作成する場合は **Application** を空欄にし、**Scope** を `Write` にして保存します。表示されたトークンをセットアップの非表示プロンプトに入力します。トークンのスコープに加え、発行ユーザーのAAP権限も必要です。 [Red Hatのトークン発行手順](https://docs.redhat.com/en/documentation/red_hat_ansible_automation_platform/2.6/secure-proc_controller_create_application)

手元にSatelliteの `admin` パスワードと、両デモで使うSlack Incoming Webhook URLを用意します。公開鍵認証が未設定ならBastionのSSHパスワードも必要です。SatelliteにRed Hat Registry認証が設定済みならRegistry入力は空欄にできます。EDA Webhook Tokenは初回に自動生成されます。

## 3. Macから統合セットアップする

```bash
git clone https://github.com/yKanaGit/aapplaybooks.git
cd aapplaybooks
./setup-demo.sh
```

RHDPドメインには `ansible-1.` を除いた部分を入力します。既定SSH公開鍵は `~/.ssh/id_rsa.pub` です。Bastionの初回接続でホスト鍵確認が表示された場合は、払い出し環境の接続先を確認して承認します。

Phase 1では、BastionからSatelliteと3台のnodeのホスト鍵、公開鍵認証、`sudo -n bash -s` でrootとして実行できることを確認します。鍵が未登録のホストだけ、OpenSSHの初回確認が表示されます。払い出し情報や信頼できるホストコンソールで得た同じ鍵種の指紋と照合し、一致した場合に承認します。既知の鍵が変わっていた場合はそのPhaseで停止します。

| Phase | 処理 |
| --- | --- |
| 0 | Macのコマンド確認、環境別Python仮想環境と依存パッケージの準備 |
| 1 | Bastionの公開鍵認証を設定し、Satelliteと3台のnodeへのSSH・sudoを確認 |
| 2 | `setup-lightspeed-simple.sh` でLightspeedの同期、Insights Clientの導入と登録を実施・検証 |
| 3 | `setup-patch-demo.sh` でContent Viewを用意し、QA／Prodの旧版、Devの更新版、ホスト割り当てとErrataを確認 |
| 4 | `restore-demo.sh` → `setup-vulnerability-report.py` → `setup-eda-patch-workflow.py` → `setup-content-view-promote.py` → `setup-patch-demo-reset.py` の順にAAPリソースを構築 |
| 5 | `setup-eda-rulebook.sh` でBastionにOSS `ansible-rulebook`、ルールブック、管理スクリプト、認証情報を配置 |
| 6 | Satellite Webhookを設定し、ルールブックを起動して待ち受けを確認 |
| 7 | SSH、Lightspeed、Content ViewとErrata、AAP、Webhook、ルールブックを読み取り専用で検証 |

完了メッセージを確認したら [DEMO-GUIDE.md](DEMO-GUIDE.md) に進みます。脆弱性の初回ベースライン作成はAAP GUIで行います。

## 4. モードと再開

以下の `example.sandbox.test` を払い出しドメインに読み替えます。

```bash
./setup-demo.sh --dry-run
./setup-demo.sh --domain example.sandbox.test --verify
./setup-demo.sh --domain example.sandbox.test --from 4
```

- `--dry-run` はPhase 0〜7の計画を表示し、資格情報の入力、SSH接続、セットアップ状態の書き込みをせずに終了します。
- `--verify` は対象環境の保存済み認証情報を使い、Phase 7を読み取り専用で実行します。構築直後またはデモ2のリセット後のベースラインが前提です。QAへ昇格したまま、またはnode1が更新済みの状態では検証に失敗します。
- 通常実行は同じドメインの直前に成功したPhaseの次から再開します。Phase 7まで完了済みの場合は再検証します。エラーのPhaseと出力を確認し、原因を直して同じドメインを指定します。
- `--from N` は同じ環境で先行Phaseが完了済みの場合に、Phase 0〜7のいずれかから再実行します。指定Phase以降の既存の完了記録は更新されます。例えばPhase 4で止まった場合は `--from 4` を使用します。
- 旧版でPhase 1まで完了済みで、Phase 2が内部ホスト鍵の未登録で止まった場合は、対話端末で `./setup-demo.sh --domain example.sandbox.test --from 1` を実行します。
- 既存のデモContent Viewは読み取り専用で確認されます。中途半端な状態でPhase 3が止まる場合はSatellite GUIで版、割り当て、Errataを確認し、ベースラインを整えてから再開します。AAPの既存構成とPhase 4で競合した場合は、該当リソースとSCM同期状態をAAP GUIで確認します。
- 強制終了でロックが残った場合は、同じドメインのセットアップが実行中でないことを確認してから、対象の空の `lock` ディレクトリを `rmdir` で取り除きます。

## 5. 認証情報とEDAの管理

Macでは `.demo-local/rhdp/<RHDP_DOMAIN>/` に接続設定 `lightspeed.env`、認証情報 `credentials.env`、進捗 `phase` とPython仮想環境が作られます。認証情報ファイルは `600` で、Gitの対象外です。Bastion初回SSHパスワードは実行中のみ使用します。EDAが使うAAP URL、OAuth Token、Webhook TokenはBastionの `~/eda-demo/credentials.env` に `600` で保存されます。Slack URLはAAPのCredentialで共用します。資格情報ファイルやWebhookヘッダーを共有ログに貼り付けないでください。

BastionへSSH接続し、`~/eda-demo` から以下を使います。

```bash
cd ~/eda-demo
./manage-rulebook.sh check
./manage-rulebook.sh status
./manage-rulebook.sh stop
./manage-rulebook.sh start
```

`check` は管理対象のプロセスがポート5000を待ち受けている場合に成功します。運用中は必要なコマンドだけ実行します。特に `stop` はリセット前、`start` はリセット成功後に使います。

## 6. 個別スクリプトでの構築・切り分け

既存環境で切り分けるときはまず `--verify` を使います。個別スクリプトに接続設定を渡す場合は、環境別の `lightspeed.env` を指定します。手動で新規構築する場合も [接続設定ひな型](config/lightspeed.env.example) の形式を使い、資格情報は環境変数か非表示入力で渡します。

| 対象 | 入口と用途 |
| --- | --- |
| SSH | `bootstrap-ssh.sh -i <公開鍵> -p <ポート> <ユーザー>@<Bastion>` は公開鍵を登録します。 |
| Lightspeed | `setup-lightspeed-simple.sh <設定> precheck` で接続・前提条件を確認し、`verify` で同期とInsightsの状態を確認します。新規の構築は `setup`、同期完了後にInsights設定だけをやり直す場合は `hosts` を使います。 |
| Content View・Errata | `setup-patch-demo.sh <設定> probe` は既存Content Viewの有無を調べ、`verify` は前段のRPMとErrata状態を読み取ります。`setup` はまだデモContent Viewがない環境用です。個別の `dry-run` はSatelliteへ照会します。 |
| AAP | `restore-demo.sh --dry-run` で共通リソースの差分を確認できます。Phase 4の順序で構築します。後続4本のPythonスクリプトは `AAP_URL`、`AAP_TOKEN` などを環境変数から読み、接続設定ファイルを位置引数に取りません。 |
| Satellite API入力 | `setup-satellite-webhook.py <設定> --lookup` は組織・ロケーションIDを取得します。脆弱性リソース作成時はこれらのIDと、Satellite API認証、Slack URL、Bastionから解決したSatelliteのSSH接続先を使います。 |
| EDA | `setup-eda-rulebook.sh <設定> precheck` でBastionを確認します。手動構築では `setup`、`deploy` の順です。手動デプロイでは管理スクリプトの起動前にAAP URL、OAuth Token、Webhook Tokenを用意します。 |
| Webhook | `setup-satellite-webhook.py <設定> --verify` は設定を照合します。新規設定時はモード指定なしで実行し、Satellite API認証とEDA Webhook Tokenを渡します。 |

Pythonの個別スクリプトを実行する場合は、環境別の `venv/bin/python` または必要パッケージを導入した手動の仮想環境を使用します。問題の切り分けと復旧手順は [TROUBLESHOOTING.md](TROUBLESHOOTING.md) を参照してください。
