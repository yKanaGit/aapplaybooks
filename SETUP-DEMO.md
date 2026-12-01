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

### RHDP環境

- Satellite 6.18.3
  - Lightspeed Technology Preview有効
  - RHEL7-Patch-Demo Content View作成済み
  - node1, node2登録済み
- AAP 2.4+ (Controller 4.5+)
  - Default Organization
  - Workshop Inventory（node1, node2含む）
  - Workshop Credential（SSH）
  - Default Execution Environment
- ansible-1（Bastion兼AAP Controller）
  - SSH key-based認証
  - sudo権限
  - RHEL 9

### Mac環境

- macOS（zsh）
- Python 3.9+
- Ansible Core 2.15+（ansible-playbookコマンド）
- SSH公開鍵（~/.ssh/id_rsa.pub等）
- Git

### 必要な認証情報

#### Satellite
- 管理者ユーザー名・パスワード
- Lightspeed API Token（Technology Preview）
- Organization名（Default Organization）

#### AAP
- OAuth 2.0 Token（Scope: Write）
- Base URL（Gateway or Controller）

#### Slack
- Incoming Webhook URL（2つ）
  - 脆弱性通知用
  - パッチ完了通知用

#### Webhook
- Bearer Token（任意の秘密文字列、自分で生成）

#### GitHub
- リポジトリURL（このリポジトリ）
- ブランチ（main）

## セットアップ手順

### 🚀 簡易セットアップ（統合スクリプト）

RHDP環境払い出し後、最小限のコマンドでデモ環境を構築：

```bash
# 1. リポジトリクローン
cd ~/
git clone https://github.com/yKanaGit/aapplaybooks.git
cd aapplaybooks

# 2. 統合セットアップスクリプト実行
./setup-demo.sh
```

**必要な入力情報**:
- RHDPドメイン（例: xxxxx.sandboxNNNN.opentlc.com）
- RHDPユーザー名
- Satellite adminパスワード
- AAP OAuth2トークン
- Slack Webhook URL（1つ）

URLやIPアドレスは自動的に導出されます。

**実行モード**:
- 通常実行: `./setup-demo.sh`
- Dry-run: `./setup-demo.sh --dry-run`
- フェーズ指定: `./setup-demo.sh --from 4`
- 検証のみ: `./setup-demo.sh --verify`

**実装済み機能**:
- Phase 0: Mac環境準備（Python仮想環境、依存パッケージ）
- Phase 1: SSH鍵認証設定（bootstrap-ssh.sh）
- Phase 2: Lightspeed on Satellite構築（setup-lightspeed-simple.sh）
- Phase 3: Content View構築（setup-patch-demo.sh）
- Phase 4: AAP resources構築（各種Pythonスクリプト）
- Phase 5: EDA rulebook環境構築（setup-eda-rulebook.sh）
- Phase 6: Satellite webhook設定（setup-satellite-webhook.py）
- Phase 7: 最終検証

**実環境での未検証項目**:
- 全Phase統合実行
- エラー時の自動リカバリー
- 複数RHDP環境間での認証情報分離
- restore-demo.shの非対話実行
- EDA rulebook自動起動

---

### Phase別構築手順（推奨）

以下の手順で個別にセットアップを実施できます。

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
./setup-vulnerability-report.py lightspeed.env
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

初回実行でベースライン作成:
```bash
# AAP UIから実行:
# Job Template: RHEL-Vulnerability-Report
# Extra Variables:
#   slack_incoming_webhook_url: <Slack Webhook URL>
```

**ベースラインファイル**: `satellite-vulnerability/output/vulnerability_baseline.json`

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

既存のデモ環境に対して、パッケージ情報の再送信とErrata状態の検証のみを実行：

```bash
./setup-patch-demo.sh lightspeed.env verify
```

**実施内容**:
- 既存Content Viewとホスト割り当ての検証
- katello-host-toolsの導入（未導入の場合）
- パッケージ情報の強制アップロード
- Errata Applicable/Installable検証（最大120秒待機）
- Insights data送信

**使用ケース**:
- Step 14でInstallable=Yesの誤判定が発生した場合
- katello-host-toolsが未導入だった場合
- パッケージ情報とSatelliteの同期ずれを解消したい場合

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

./setup-eda-patch-workflow.py lightspeed.env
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
./setup-content-view-promote.py lightspeed.env
```

**実施内容**:
- RHEL-Content-View-Promote Job Template作成
- Survey: promote_modeのみ（dry-run/promote）
- **自動機能**: Dev環境のバージョンを自動取得してQAへ昇格

#### 5. デモリセットJob作成

```bash
./setup-patch-demo-reset.py lightspeed.env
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

ansible-1にSSHログインして起動:

```bash
ssh -p <PORT> <USER>@<ansible-1-host>

# 環境変数設定
export AAP_URL='https://your-aap-controller-url'
export AAP_TOKEN='your-aap-oauth-token'
export WEBHOOK_TOKEN='your-webhook-secret-token'

# Rulebook起動
cd ~/eda-demo
./manage-rulebook.sh start

# 状態確認
./manage-rulebook.sh status
# Status: RUNNING
# Webhook: Listening on port 5000 ✓

# ログ確認
./manage-rulebook.sh logs
# Ctrl+C で終了

exit
```

**注意事項**:
- AAP_TOKENとWEBHOOK_TOKENは毎回設定必要
- ansible-rulebook停止中のWebhookは受信されない（再送なし）
- デモリセット時は手動停止が必要

## デモ実行

### デモ①: 脆弱性通知

1. **差分検知**:
```bash
# AAP UI: Job Template: RHEL-Vulnerability-Diff
# Launch with Survey:
#   - slack_incoming_webhook_url: <Slack Webhook URL>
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
export AAP_URL='https://your-aap-controller-url'
export AAP_TOKEN='your-aap-oauth-token'
export WEBHOOK_TOKEN='your-webhook-secret-token'
./manage-rulebook.sh start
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
# EDA_CONTROLLER_TOKEN環境変数が設定されているか確認
echo $AAP_TOKEN
# 未設定の場合は再度export
```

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

- Tokenやパスワードはlightspeed.envに記載しない
- 環境変数または対話入力で指定
- .gitignoreで秘密情報を保護
- ansible-rulebook logは600権限

### ファイル構成

```
aapplaybooks/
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
