# Red Hat統合デモ環境セットアップガイド

新規RHDP環境でLightspeed脆弱性通知デモとEDAパッチ適用デモを構築する手順書です。

## デモ構成

### デモ①: Lightspeed in Satellite脆弱性通知

**フロー**:
1. Satellite Lightspeed APIで脆弱性情報取得
2. CVE差分検知（前回実行との比較）
3. 重要度TOP10のSlack通知
4. 影響ホストとパッチ適用可否を含む通知

**主要コンポーネント**:
- `satellite_vulnerability.py` - 脆弱性情報取得
- `satellite-vulnerability-report.yml` - AAP Job Template
- `satellite-vulnerability-diff.yml` - 差分検知Job Template
- Slack Incoming Webhook

### デモ②: EDAパッチ適用自動化

**フロー**:
1. AAP GUIからContent View昇格（Dev→QA）
2. Satellite Webhook送信
3. ansible-rulebook（OSS EDA）がイベント検知
4. AAP Workflow自動起動
5. パッチ適用・検証
6. Slack完了通知

**主要コンポーネント**:
- OSS ansible-rulebook 1.3.2（ansible-1上）
- Satellite Webhook
- AAP Workflow（Check→Apply→Verify→Notify）
- デモリセット機能

## 前提条件

- 新規RHDP環境。Satellite 6.18.3、AAP 2.4〜2.6、RHEL 9のBastionを使用します。
- SatelliteにソースContent View `RHEL7`、ライフサイクル環境 `RHEL7_Dev`、`RHEL7_QA`、`RHEL7_Prod`、対象ホストが払い出し済みであること。
- AAPに `Default` Organization、`Workshop Inventory`、`Workshop Credential`、`Default execution environment` があること。AAP GUIでWriteスコープのOAuth Tokenを発行してください。
- Bastionから `ec2-user` で `satellite`、`node1`、`node2`、`node3` にSSH接続できること。BastionがこれらのSSHホスト鍵を信頼しており、対象ホストでパスワードなしのsudoが使えること。
- MacにPython 3.10以降、Git、OpenSSH、OpenSSL、curl、jq、SSH公開鍵があること。対応する秘密鍵をデフォルトのSSH設定かSSH Agentから使えるようにしてください。

## セットアップ手順

### 新規RHDP環境をまとめてセットアップ

```bash
git clone https://github.com/yKanaGit/aapplaybooks.git
cd aapplaybooks
./setup-demo.sh --domain example.sandbox.test
```

`--domain` を省略すると最初にRHDPドメインを尋ねます。 `ansible-1.` を除いたドメインを指定してください。BastionのSSHユーザーは既定で `student`、ポートは `22` です。セットアップ開始時にSatelliteの `admin` パスワード、AAP OAuth Token、両デモで共用するSlack Incoming Webhook URLを入力します。Red Hat Registry認証がSatelliteに設定済みの場合はRegistry入力を空欄にできます。Bastionの公開鍵認証が未設定の場合は、初回SSHのホスト鍵確認とBastionパスワードの入力も先に行います。Bastionパスワードはその実行中のSSH登録に使い、保存しません。

| Phase | 実施内容 |
| --- | --- |
| 0 | Macの前提コマンドを確認し、Python仮想環境と依存関係を準備 |
| 1 | `bootstrap-ssh.sh` で公開鍵認証を設定 |
| 2 | Lightspeedを構築し、node1・node2・node3にInsights Clientを導入、node1・node2を登録 |
| 3 | Satellite Content Viewとパッチ適用前のベースラインを準備 |
| 4 | `restore-demo.sh`、脆弱性レポート、EDA Workflow、Content View昇格、リセットの順にAAPリソースを構築 |
| 5 | BastionにOSS ansible-rulebook環境、Rulebook、管理スクリプト、認証情報を配置 |
| 6 | Satellite Webhookを設定し、BastionでRulebookを起動してポート5000の待ち受けを確認 |
| 7 | Lightspeed、Satellite、AAP、Webhook、Rulebookを読み取り専用で確認 |

```bash
./setup-demo.sh --dry-run
./setup-demo.sh --domain example.sandbox.test --verify
./setup-demo.sh --domain example.sandbox.test --from 4
```

- `--dry-run` は実行計画を表示します。認証情報やSSH接続は不要です。
- `--verify` は選択した環境の保存情報を読み、Phase 7だけを実行します。検証はパッチ適用前のベースラインを期待するため、GUIから昇格やパッチ適用を行った後に確認する場合は、先にデモのリセット手順を完了してください。
- 通常実行は直前に完了したPhaseの次から再開します。全Phase完了済みなら再検証します。`--from N` は前段が同じ環境で完了している場合に使えます。Phase内で失敗した場合は修正後に同じコマンドを再実行します。
- 作成済みのContent Viewは読み取り専用でベースラインを検査します。Phase 3の途中で止まり検査に失敗する場合は、Satellite GUIで作成済みのバージョン、ホスト割り当て、Errata状態を確認し、ベースラインを復旧してから再開してください。
- Phase 4で既存AAPリソースとの競合が報告された場合は、エラーに表示されたProjectやテンプレートをAAP GUIで確認し、競合を解消してからPhase 4を再実行します。
- Macの認証情報と進捗は `.demo-local/rhdp/<RHDP_DOMAIN>/` に保存されます。EDA Webhook Tokenは初回に生成して同じ環境で再利用します。Bastionの `~/eda-demo/credentials.env` は所有者だけが読み書きできます（`600`）。

構築完了後はAAP GUIからデモを操作します。初回の脆弱性ベースラインは `RHEL-Vulnerability-Diff` のSurveyで `initialize` を選んで作成します。

### 個別スクリプトでの構築・切り分け

以下の手順では、手動で作成したルートディレクトリの `lightspeed.env` を使います。統合セットアップで生成した接続設定を使う場合は、対象環境の `.demo-local/rhdp/<RHDP_DOMAIN>/lightspeed.env` を指定してください。

### Phase 0: Mac環境準備

#### 1. リポジトリクローン

```bash
cd ~/
git clone https://github.com/yKanaGit/aapplaybooks.git
cd aapplaybooks
```

#### 2. Python仮想環境作成

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install --upgrade pip
pip install -r requirements.txt
```

**requirements.txtの内容**:
- requests
- urllib3
- PyYAML

#### 3. lightspeed.env作成

```bash
cp config/lightspeed.env.example lightspeed.env
```

**lightspeed.env設定項目**:
```bash
# RHDP Environment
BASTION_USER=your-rhdp-user
BASTION_HOST=ansible-1.xxxxx.sandboxNNNN.opentlc.com
BASTION_PORT=22

# Satellite
SATELLITE_HOST=satellite.xxxxx.sandboxNNNN.opentlc.com
SATELLITE_USER=admin

# Insights SSH User (node1/node2 login user)
INSIGHTS_SSH_USER=ec2-user
```

**セキュリティ注意**:
- lightspeed.envは.gitignoreに登録済み（Git管理対象外）
- パスワードやTokenはlightspeed.envに記載しない
- 環境変数または対話入力で指定

### Phase 1: SSH Access確立

```bash
# lightspeed.envから環境変数を読み込む
source lightspeed.env

# bootstrap-ssh.shを実行
./bootstrap-ssh.sh ${BASTION_USER}@${BASTION_HOST}

# またはポート番号を指定する場合
./bootstrap-ssh.sh -p ${BASTION_PORT} ${BASTION_USER}@${BASTION_HOST}

# または別の公開鍵を使う場合
./bootstrap-ssh.sh -i ~/.ssh/id_ed25519.pub ${BASTION_USER}@${BASTION_HOST}
```

**実施内容**:
- Mac SSH公開鍵をansible-1に追加
- authorized_keys権限修正（400モードの場合も対応）
- 既存の公開鍵を保持
- 同一公開鍵の重複登録を防止
- パスワードなしSSH接続を検証

**確認方法**:
```bash
ssh -p ${BASTION_PORT} ${BASTION_USER}@${BASTION_HOST}
# パスワード入力なしでログインできればOK
exit
```

### Phase 2: Lightspeed環境構築

#### 1. Lightspeed on-premises初期セットアップ

**通常セットアップ（全Phase実行）**:
```bash
# source lightspeed.env で環境変数を読み込み済みであること
./setup-lightspeed-simple.sh lightspeed.env setup
```

**実施内容**:
- Phase 1: DNS設定
- Phase 2: Red Hat Registryログイン
- Phase 3: Lightspeed on-premisesインストール
- Phase 4: 脆弱性データ同期
  - 既存reposcan処理の完了待機（最大10分）
  - CVE map download（systemctl経由）
  - VMaaS reposcan（systemctl経由）
  - journalctlログから同期結果を確認（CVE件数、リポジトリ件数）
- Phase 5: Insights Client導入・登録

**確認方法**:
- Satellite UI: Hosts → Insights → すべてのホストが登録済み
- Satellite UI: Content Views → RHEL7-Patch-Demo確認

**トラブルシューティング - HTTP 429エラー**:

Phase 4で以下のエラーが発生した場合：
```
⚠ HTTP 429: Another task already in progress
```

原因:
- Lightspeed初回起動時にreposcan処理が自動実行される
- スクリプトからの同期要求と競合

対処方法:
```bash
# 1. ansible-1にSSHログイン
ssh -p ${BASTION_PORT} ${BASTION_USER}@${BASTION_HOST}

# 2. Satelliteにログイン
ssh ${SATELLITE_USER}@${SATELLITE_HOST}

# 3. reposcan処理の完了を確認
sudo systemctl status iop-service-vuln-vmaas-reposcan.service
# Status: inactive (dead) になるまで待つ（5-10分程度）

# 4. VMaaS Syncを手動実行
sudo systemctl start iop-service-vuln-vmaas-sync.service

# 5. 同期完了を確認
sudo systemctl status iop-service-vuln-vmaas-sync.service
# Status: inactive (dead) になればOK

# 6. 同期結果を確認
sudo journalctl -u iop-service-vuln-vmaas-sync.service --no-pager | grep -E "Synced.*CVEs|Synced.*repositories"
# 例: Synced 68997 CVEs, Synced 10 repositories

# 7. ホスト登録から再開
exit  # Satelliteから抜ける
exit  # ansible-1から抜ける

# Macから再実行（hostsモード）
./setup-lightspeed-simple.sh lightspeed.env hosts
```

**ホスト登録のみ実行（hostsモード）**:

Lightspeed導入済みで脆弱性データ同期済みの環境に対して、Phase 5（Insights Client導入・登録）とFinal Verificationのみを実行:

```bash
./setup-lightspeed-simple.sh lightspeed.env hosts
```

前提条件確認:
- Lightspeedコンテナが起動済み（7個以上）
- VMaaS Sync serviceが正常終了している（ExecMainStatus=0）
- journalctlログに同期結果が記録されている（CVE件数、リポジトリ件数）

確認コマンド:
```bash
# Lightspeedコンテナ数確認
sudo podman ps --filter 'label=com.redhat.component' --format '{{.Names}}' | grep iop | wc -l

# VMaaS Sync終了コード確認
sudo systemctl show -p ExecMainStatus iop-service-vuln-vmaas-sync.service --value

# 同期結果確認（実際のログ形式）
sudo journalctl -u iop-service-vuln-vmaas-sync.service --no-pager | grep -E "Fetched.*CVEs from VMaaS|Fetched.*repos|Finished syncing CVE metadata|VMaaS sync finished"
```

**既知の問題**:

Phase 4のreposcan中に以下のエラーが発生する場合があります:
```
PostgreSQL: stack depth limit exceeded
```

このエラーはRHEL 8リポジトリのパッケージ関連付け処理で発生します。RHEL 7の脆弱性評価への影響は未確認です。

#### 2. AAP Lightspeed Credential Type作成

Credential Typeは手動作成またはrestore-demo.sh経由で作成します。

**手動作成の場合**:
1. AAP UI → Credential Types → Add
2. Name: `Satellite Lightspeed API`
3. Input Configuration:
```yaml
fields:
  - id: satellite_url
    type: string
    label: Satellite URL
  - id: satellite_username
    type: string
    label: Satellite Username
  - id: satellite_password
    type: string
    label: Satellite Password
    secret: true
  - id: satellite_organization_id
    type: string
    label: Satellite Organization ID
  - id: lightspeed_token
    type: string
    label: Lightspeed API Token
    secret: true
required:
  - satellite_url
  - satellite_username
  - satellite_password
  - satellite_organization_id
  - lightspeed_token
```

4. Injector Configuration:
```yaml
env:
  LIGHTSPEED_TOKEN: '{{ lightspeed_token }}'
  SATELLITE_ORGANIZATION_ID: '{{ satellite_organization_id }}'
  SATELLITE_PASSWORD: '{{ satellite_password }}'
  SATELLITE_URL: '{{ satellite_url }}'
  SATELLITE_USERNAME: '{{ satellite_username }}'
```

#### 3. AAP Credential作成

AAP UI → Credentials → Add:
- Name: `Satellite Lightspeed API`
- Credential Type: `Satellite Lightspeed API`
- Satellite URL: `https://satellite.xxxxx.sandboxNNNN.opentlc.com`
- Satellite Username: `admin`
- Satellite Password: `<Satelliteパスワード>`
- Satellite Organization ID: `1`（通常1）
- Lightspeed API Token: `<LightspeedトークンまたはSatelliteパスワード>`

#### 4. AAP脆弱性通知Job Template作成

```bash
# Satellite/AAP認証情報を環境変数で設定
export SATELLITE_URL='https://satellite.example.com'
export AAP_URL='https://ansible-1.example.com'
export AAP_TOKEN='your-aap-oauth-token'

# Job Template作成
./setup-vulnerability-report.py
```

**実施内容**:
- RHEL-Vulnerability-Report Job Template作成
- RHEL-Vulnerability-Diff Job Template作成

**確認方法**:
```bash
# AAP UI: Job Templates
#   - RHEL-Vulnerability-Report
#   - RHEL-Vulnerability-Diff
```

#### 5. 脆弱性通知の初期化

AAP GUIで `RHEL-Vulnerability-Diff` を起動し、Surveyで実行モード `initialize` を選びます。実行時に使うSlack URLはAAPの `Slack Incoming Webhook` Credentialから読み込まれます。

### Phase 3: Satellite Content View準備

#### 初回セットアップ

```bash
# Dry-run（確認のみ）
./setup-patch-demo.sh lightspeed.env dry-run

# 実行
./setup-patch-demo.sh lightspeed.env setup
```

**実施内容**:
- RHEL7-Patch-Demo Content View作成
- Errata Filter作成（RHSA-2023:7743除外）
- 初期バージョン昇格（Dev/QA/Prod）
- katello-host-toolsの導入とパッケージ情報アップロード
- パッチ適用後バージョン昇格（Dev）
- node1→QA, node2→Prod割り当て
- Errata Applicable/Installable検証（最大120秒待機）

**確認方法**:
```bash
# Satellite UI: Content Views → RHEL7-Patch-Demo
# - 2つのバージョン存在
# - Dev環境: 新バージョン（RHSA含む）
# - Prod環境: 旧バージョン（RHSA除外）
```

#### Errata検証のみ（verifyモード）

```bash
./setup-patch-demo.sh lightspeed.env verify
```

Content Viewの存在、ホストのRPM、ErrataのApplicable/Installable状態を調べます。パッケージ情報が古い場合の明示的な再送信手順は「Errata Installable誤判定」を参照してください。

### Phase 4: AAP Patch Workflow作成

#### 1. RHEL-Patch-Demo Project作成

**オプションA: 手動作成**:
1. AAP UI → Projects → Add
2. Name: `RHEL-Patch-Demo`
3. SCM Type: `Git`
4. SCM URL: `https://github.com/yKanaGit/aapplaybooks.git`
5. SCM Branch: `main`
6. Update → Launch

**オプションB: restore-demo.sh使用**:
```bash
./restore-demo.sh
# 対話入力でProject作成
```

**確認方法**:
```bash
# AAP UI: Projects → RHEL-Patch-Demo → Sync確認
```

#### 2. Slack Incoming Webhook Credential作成

AAP UI → Credentials → Add:
- Name: `Slack Incoming Webhook`
- Credential Type: `Slack Incoming Webhook`（要手動作成）
- Webhook URL: `<Slack Webhook URL>`

**Credential Type作成**（手動）:
```yaml
# Input Configuration
fields:
  - id: webhook_url
    type: string
    label: Slack Incoming Webhook URL
    secret: true
required:
  - webhook_url

# Injector Configuration
env:
  SLACK_INCOMING_WEBHOOK_URL: '{{ webhook_url }}'
```

#### 3. EDA Patch Workflow作成

```bash
export AAP_URL='https://ansible-1.example.com'
export AAP_TOKEN='your-aap-oauth-token'

./setup-eda-patch-workflow.py
```

**実施内容**:
- 5つのJob Template作成:
  - RHEL-EDA-Patch-Check
  - RHEL-EDA-Patch-Apply
  - RHEL-EDA-Patch-Verify
  - RHEL-EDA-Patch-Notify
  - （RHEL-Content-View-Promote）
- 1つのWorkflow作成:
  - RHEL-Patch-EDA-Workflow

**確認方法**:
```bash
# AAP UI: Job Templates（5つ確認）
# AAP UI: Workflow Templates → RHEL-Patch-EDA-Workflow
#   - Visualizer: Check→Apply→Verify→Notify確認
```

#### 4. Content View昇格Job作成

```bash
./setup-content-view-promote.py
```

**実施内容**:
- RHEL-Content-View-Promote Job Template作成
- Survey: promote_modeのみ（dry-run/promote）
- **自動機能**: Dev環境のバージョンを自動取得してQAへ昇格

#### 5. デモリセットJob作成

```bash
./setup-patch-demo-reset.py
```

**実施内容**:
- RHEL-Patch-Demo-Reset Job Template作成
- **自動機能**: Prod環境のバージョンを自動取得してQAへforce promote

### Phase 5: EDA Rulebook環境構築

#### 1. 事前確認

```bash
./setup-eda-rulebook.sh lightspeed.env precheck
```

**確認項目**:
- ansible-1 SSH接続
- RHEL 9確認
- Python 3.11、Java 17（未導入OK）
- 既存EDA環境
- ansible-rulebookプロセス状態

#### 2. ansible-rulebook環境構築

```bash
# ansible-rulebook稼働中の場合は事前に停止
./setup-eda-rulebook.sh lightspeed.env setup
```

**実施内容**:
- Python 3.11、Java 17インストール
- Python仮想環境作成（~/eda-demo/venv）
- ansible-core 2.19.15
- ansible-rulebook 1.3.2
- ansible.eda 2.13.0

#### 3. Rulebook配置

```bash
# Satellite認証情報設定
export SATELLITE_URL='https://satellite.example.com'
export SATELLITE_USERNAME='admin'
export SATELLITE_PASSWORD='your-password'

./setup-eda-rulebook.sh lightspeed.env deploy
```

**実施内容**:
- Rulebook配置（~/eda-demo/satellite-promote.yml）
- **動的設定**:
  - Organization ID: Satellite APIから自動取得
  - Content View ID: RHEL7-Patch-DemoのIDを自動取得
  - ansible-1内部IP: ルーティング情報から自動検出
- 管理スクリプト配置（~/eda-demo/manage-rulebook.sh）

**確認方法**:
```bash
ssh -p <PORT> <USER>@<ansible-1-host>
ls ~/eda-demo/
# satellite-promote.yml, manage-rulebook.sh, venv/, collections/確認
exit
```

### Phase 6: Satellite Webhook設定

```bash
# Webhook Token生成（例）
export WEBHOOK_TOKEN=$(openssl rand -hex 32)
echo "WEBHOOK_TOKEN=${WEBHOOK_TOKEN}"  # 後で使用するため記録

# Webhook設定自動化
export SATELLITE_URL='https://satellite.example.com'
export SATELLITE_USERNAME='admin'
export SATELLITE_PASSWORD='your-password'

./setup-satellite-webhook.py lightspeed.env
```

**実施内容**:
- Webhook Template作成（Katello Promote JSON）
- Webhook作成（EDA-Content-View-Promote）
- **動的設定**:
  - Organization ID自動取得
  - Location ID自動取得
  - ansible-1内部IP自動取得
- URL: `http://<ansible-1-ip>:5000/endpoint`
- 認証: Bearer Token

**確認方法**:
```bash
# Satellite UI: Administer → Webhook Templates
#   - Katello Promote JSON確認
# Satellite UI: Administer → Webhooks
#   - EDA-Content-View-Promote確認（Enabled: true）
```

## EDA Rulebook起動

統合セットアップでRulebookは起動済みです。Bastionに再接続して起動・確認する場合は、配置済みの `~/eda-demo/credentials.env` が自動で読み込まれます。

```bash
ssh -p <PORT> <USER>@<ansible-1-host>
cd ~/eda-demo
./manage-rulebook.sh start
./manage-rulebook.sh check
./manage-rulebook.sh status
```

個別手順で認証情報ファイルを配置していない場合は、起動前に `AAP_URL`、`AAP_TOKEN`、`WEBHOOK_TOKEN` をSSHセッションの環境変数に設定してください。Rulebook停止中に送られたWebhookはこの構成では再送されません。デモリセット前はRulebookを停止します。

## デモ実行

### デモ①: 脆弱性通知

1. **差分検知**:
```bash
# AAP UI: Job Template: RHEL-Vulnerability-Diff
# Launch with Survey:
#   - 実行モード: detect
#   - Slack通知実行: true
```

2. **Slack確認**:
   - 重要度TOP10の脆弱性通知
   - 影響ホスト数
   - パッチ適用可否

### デモ②: EDAパッチ適用

1. **Content View昇格**:
```bash
# AAP UI: Job Template: RHEL-Content-View-Promote
# Launch with Survey:
#   - 実行モード: promote
```

**内部動作**:
- Dev環境のバージョンを自動取得
- 対象RHSAが含まれているか検証
- QA環境へ昇格

2. **Satellite Webhook自動送信**:
   - Satelliteが昇格成功時にWebhook送信

3. **ansible-rulebook検知**:
```bash
# ansible-1上でログ確認:
ssh -p <PORT> <USER>@<ansible-1-host>
cd ~/eda-demo
./manage-rulebook.sh logs
# Webhookイベント受信ログ確認
# Workflow起動ログ確認
```

4. **AAP Workflow自動実行**:
```bash
# AAP UI: Jobs
#   - RHEL-Patch-EDA-Workflow実行中確認
#   - Check→Apply→Verify→Notify順次実行
```

5. **Slack完了通知確認**:
   - パッチ適用結果
   - node1適用済み、node2未適用
   - 適用パッケージ情報

### デモリセット

```bash
# 1. ansible-rulebook停止（必須）
ssh -p <PORT> <USER>@<ansible-1-host>
cd ~/eda-demo
./manage-rulebook.sh stop
exit

# 2. AAP UIからリセット実行:
# Job Template: RHEL-Patch-Demo-Reset
# Launch with Survey:
#   - reset_mode: reset
```

**内部動作**:
- Prod環境のバージョンを自動取得
- Dev/Prodバージョンが異なることを確認
- ProdバージョンをQAへforce promote
- node1のcurl/libcurlをダウングレード
- Dev/Prod環境は変更されないことを検証

**リセット後**:
```bash
# 3. ansible-rulebook再起動
ssh -p <PORT> <USER>@<ansible-1-host>
cd ~/eda-demo
./manage-rulebook.sh start
./manage-rulebook.sh check
exit
```

## トラブルシューティング

### Errata Installable誤判定

**症状**: Step 14で"RHSA is Installable (should not be)"エラーが発生

**原因**: katello-host-toolsが未導入のため、Satelliteがホストの正確なパッケージ情報を持っていない

**背景**:
- Satellite REST APIとHammer CLIは、ホストからアップロードされたパッケージリストに基づいてErrata Installableを判定
- katello-host-toolsが未導入の場合、パッケージ情報が古い、または不完全な状態
- yumリポジトリからパッケージが取得できない場合でも、Satellite上の情報が更新されないとInstallable=Yesと誤判定される

**対処方法**:

1. verifyモードで再検証（推奨）:
```bash
./setup-patch-demo.sh lightspeed.env verify
```

2. 手動で対処する場合:
```bash
# node1とnode2で実行
yum install -y katello-host-tools
katello-enabled-repos-upload --force
katello-package-upload --force

# 数分待機後、Hammer CLIで確認
hammer erratum list --organization 'Default Organization' \
  --host-id <HOST_ID> --errata-restrict-installable true \
  --search 'errata_id = RHSA-2023:7743'
# 結果が[]になればOK
```

**検証ポイント**:
- curl/libcurlの旧バージョンがホストに維持されていること
- yumリポジトリから新バージョンが取得できないこと（QA/Prod環境）
- Satellite上のパッケージリストが最新であること

**注意事項**:
- Errata再計算タスクを実行しても、ホストからのパッケージ情報アップロードなしでは解決しない
- katello-enabled-repos-uploadとkatello-package-uploadの実行後、Satellite側の反映に最大2分程度かかる場合がある
- setup-patch-demo.shのStep 14は、最大120秒、10秒間隔で自動的にリトライする

### Content View昇格Job失敗

**症状**: "Target RHSA not found in Content View Version"

**原因**: Dev環境のContent ViewにRHSAが含まれていない

**対処**:
1. setup-patch-demo.sh再実行
2. Satellite UIでContent View確認
3. Errata Filterが正しく設定されているか確認

### ansible-rulebook起動失敗

**症状**: "Port 5000 is already in use"

**対処**:
```bash
ssh -p <PORT> <USER>@<ansible-1-host>
ss -tlnp | grep 5000
# プロセス確認して停止
```

**症状**: "controller_token or controller_username and controller_password is required"

**対処**:
```bash
ls -l ~/eda-demo/credentials.env
cd ~/eda-demo
./manage-rulebook.sh check
```

統合セットアップで認証情報の配置が必要な場合は、MacからPhase 5を再実行します。個別手順では起動セッションに `AAP_TOKEN` が設定されているか、値を表示せずに確認します。

### Webhook未送信

**対処**:
1. Satellite UI: Webhooks → EDA-Content-View-Promote → Enabled確認
2. ansible-rulebookが起動しているか確認
3. ログ確認: `./manage-rulebook.sh logs`

### デモリセット失敗

**症状1**: "Dev and Prod must have different versions"

**対処**:
- setup-patch-demo.sh再実行
- Dev環境にのみ新バージョンが昇格されているか確認

**症状2**: "list object has no element 0" または昇格後の検証でタイムアウト

**原因**: Satellite APIのContent View Version情報反映に遅延が発生

**対処**:
- 自動的にリトライされます（最大120秒、5秒間隔）
- タイムアウトした場合は、数分待機後に再実行してください
- QAのContent Viewは既にリセット済みで、node1のRPMだけが未リセットの場合でも、安全に再実行できます

**技術詳細**:
- rhel-patch-demo-reset.ymlは昇格タスク成功後、Content View Version APIの状態反映を待機します
- APIが一時的に空配列や古い情報を返す場合でも、エラーにならずリトライします
- バージョン番号（v1.0/v2.0、v3.0/v4.0など）は環境に応じて動的に決定されます

## 参考情報

### Content Viewバージョン管理

**重要な変更点**:
- バージョン番号の手動入力は不要
- Dev環境のバージョンを自動取得してQA昇格
- Prod環境のバージョンを自動取得してリセット
- 3.0/4.0環境でも1.0/2.0環境でも動作

### セキュリティ

- 統合セットアップはToken、パスワード、Slack URLを非表示で取得し、Git対象外の環境別認証情報ファイルに保存します。
- BastionのEDA認証情報ファイルとRulebookのログは `600` で作成します。
- 途中でプロセスが強制終了し、次の実行時にロックが残っている場合は、同じ環境のセットアップが動いていないことを確認してから `rmdir .demo-local/rhdp/<RHDP_DOMAIN>/lock` で空のロックディレクトリを取り除きます。

### ファイル構成

```
aapplaybooks/
├── setup-demo.sh                 # Phase 0〜7の統合セットアップ
├── restore-demo.sh               # AAP共通リソース復元と検証
├── requirements.txt              # Python依存ライブラリ
├── lightspeed.env                # RHDP環境設定（Git管理外）
├── bootstrap-ssh.sh              # SSH公開鍵登録
├── setup-lightspeed-simple.sh    # Lightspeed環境構築
├── setup-patch-demo.sh           # Satellite Content View準備
├── setup-vulnerability-report.py # 脆弱性通知Job作成
├── setup-eda-patch-workflow.py   # EDA Workflow作成
├── setup-content-view-promote.py # CV昇格Job作成
├── setup-patch-demo-reset.py     # リセットJob作成
├── setup-eda-rulebook.sh         # ansible-rulebook環境構築
├── setup-satellite-webhook.py    # Satellite Webhook設定
├── aap-resources/                # AAP リソース定義
├── eda-rulebooks/                # EDA Rulebook定義
├── webhook-templates/            # Webhook Template（ERB）
└── scripts/eda/                  # EDA管理スクリプト
```

## 次のステップ

1. デモ通しテスト実施
2. Slack通知フォーマット調整
3. 追加のContent View・ホスト登録
4. CI/CDパイプライン統合（将来）
