# Red Hat AAP RHEL パッチデモの復元

macOS の zsh から `./restore-demo.sh` を実行すると、AAP のデモ設定を復元できます。AAP 2.4（Controller 4.5.x）の従来型 API と、AAP 2.5／2.6（Controller 4.6.x／4.7.x）の Gateway 経由の API に対応しています。

## 統合デモ

Mac で待ち受けを起動し、AAP 管理画面から `RHEL-Slack-Notification` を実行すると、Slack 承認から結果通知までのデモを繰り返せます。初めて使う場合も、設定済みの環境で再開する場合も、[セットアップと再開手順](SETUP.md) を参照してください。

## 運用ドキュメント

- [構成とファイル分類](ARCHITECTURE.md)
- [セットアップと再開](SETUP.md)
- [新しい OpenTLC 環境への復元](RESTORE.md)
- [設定と秘密情報の管理](CONFIGURATION.md)
- [トラブルシューティング](TROUBLESHOOTING.md)

## 初回セットアップ

[SETUP.md](SETUP.md) に Mac、AAP、Slack の準備から統合デモの起動までの手順をまとめています。

必要なモジュールは `ansible.builtin` に含まれます。追加 Collection は空の `rhel-patch-demo-restore/requirements.yml` に明示しています。各起動でローカルの Ansible 構文とモジュール解決を検証します。復元は検出した Controller REST API を使用し、既存オブジェクトを更新し得る従来の `awx.awx` モジュール呼び出しと、複数サービス対象の `infra.aap_configuration.dispatch` は実行経路から外しています。`restore_aap.yml` は既定でローカル定義を検証し、実行モードを指定すると同じ対話式ツールを呼び出します。 [Controller REST API](https://docs.redhat.com/en/documentation/red_hat_ansible_automation_platform/2.6/develop-assembly_controller_api_browsing_api) · [Credential Type](https://docs.redhat.com/en/documentation/red_hat_ansible_automation_platform/2.6/secure-assembly_controller_custom_credentials) · [AAP API の変更](https://docs.redhat.com/en/documentation/red_hat_ansible_automation_platform/2.6/upgrade-assembly_upgrade_api_changes) · [旧 AWX 24.6.1 Job Template モジュール](https://github.com/ansible/awx/blob/24.6.1/awx_collection/plugins/modules/job_template.py) · [旧 AWX 24.6.1 Workflow Node モジュール](https://github.com/ansible/awx/blob/24.6.1/awx_collection/plugins/modules/workflow_job_template_node.py) · [Configuration as Code の設定形式](https://github.com/redhat-cop/infra.aap_configuration/blob/devel/docs/GETTING_STARTED.md)

## 実行

初回セットアップで使用した仮想環境を有効にします。

```zsh
./restore-demo.sh --dry-run
./restore-demo.sh
```

AAP のベース URL、OAuth トークン、Organization、Inventory、ホスト名、SSH Credential、Execution Environment、GitHub URL の順に入力します。`Default`、`Workshop Inventory`、`node1.example.com` などの既定値は Enter で選べます。新規作成予定と再利用予定を確認し、本実行で作成と通知変数の更新を承認する場合は `RESTORE` と入力してください。新規 Project の初回 SCM 同期は AAP が自動で開始します。ツールは同期結果を読み取り、プレイブックが揃ってから残りのリソースを作成します。

接続先の判定では、まず `GET /api/controller/v2/ping/` を試し、HTTP 404 の場合に `GET /api/v2/ping/` を試します。判定した API の `me/` で OAuth 認証を確認し、以降の読み取りと承認済みの作成処理で同じ API を使用します。 [AAP 2.4 Controller API ガイド](https://docs.redhat.com/en/documentation/red_hat_ansible_automation_platform/2.4/html-single/automation_controller_api_overview/automation_controller_api_overview)

端末から Ansible Playbook を直接実行する場合も、同じ対話入力と承認手順を利用できます。

```zsh
ansible-playbook -i localhost, rhel-patch-demo-restore/restore_aap.yml \
  -e restore_demo_mode=dry-run -e "restore_demo_tty=$(tty)"
ansible-playbook -i localhost, rhel-patch-demo-restore/restore_aap.yml \
  -e restore_demo_mode=restore -e "restore_demo_tty=$(tty)"
```

Dry Run は GitHub と AAP に GET のみ送信します。Ansible Check Mode を使用せず、承認前および Dry Run 中は API クライアントが書き込みを拒否します。完全に一致する構成は再実行時に再利用します。`RHEL-Slack-Notification` の Extra Variables の差分は更新予定に表示します。それ以外の既存設定に競合がある場合は停止します。既存設定に含まれ得る秘密値は差分表示でマスクします。

### 認証情報

OAuth トークンは端末で非表示入力し、選択した Controller API の Authorization ヘッダーで使用します。Slack の投稿は Mac の Slack Bolt が行います。SSH 秘密鍵は AAP の既存 Credential に保持します。

## 復元範囲

| リソース | 名前・設定 |
| --- | --- |
| Project | `RHEL-Patch-Demo` |
| Slack Inventory と Host | `Slack-Notification-Inventory`、`localhost` |
| Job Template | `RHEL-Patch-Check`、`RHEL-Patch-Apply`、`RHEL-Patch-Verify`、`RHEL-Slack-Notification` |
| Workflow と Nodes | 統合用 `RHEL-Patch-Slack-Workflow` は Check → Apply → Verify。手動用 `RHEL-Patch-Workflow` は Check → AAP Approval → Apply |

Check・Apply・Verify に `apply_patch: false` を設定します。Organization、RHEL Inventory とそのホスト、SSH Credential、Execution Environment は既存のものを再利用します。Schedule、EDA、Slack Bolt の起動、Satellite の設定、通知テンプレートの Extra Variables と統合 Workflow の Verify 追加以外の既存設定の更新、および既存リソースの削除、ジョブやワークフローの起動は復元対象外です。`RHEL-Slack-Notification` は Extra Variables の `demo_event` を AAP のジョブ成果物に出力します。既存の Webhook Credential は保持します。起動済みの AAP Workflow を Slack の専用通知から承認する手順は [Slack Bolt 連携](slack-bolt/README.md) を参照してください。

## トラブルシューティング

- HTTPS エラーの場合は Gateway または Controller のベース URL、証明書チェーン、ネットワークを確認します。社内 CA を使う場合は、公開ルートも含む信頼済み CA バンドルを Python の `SSL_CERT_FILE` に指定できます。
- HTTP 401 や 403 の場合は接続先で発行した OAuth トークンの有効期限、スコープ、対象リソースへのアクセス権を確認します。
- GitHub の照合では、指定ブランチのコミット SHA を取得し、そのコミットを指定して Contents API で両プレイブックを読み取ります。不一致時は GitHub 側のリポジトリー、ブランチ、ファイルパス、コミット SHA と、ローカルの絶対パスに加え、両方の Git Blob SHA、改行と文字コードの情報を表示します。照合は作業ツリーのバイト列を使うため、Git の改行変換などによって `git diff` の結果と異なることがあります。非公開 GitHub と GitHub Enterprise は未対応です。
- 既存の Slack Inventory に localhost がない場合や Workflow が部分構成の場合は競合として停止します。中断や API エラーで作成が途中まで進んだ場合は、結果に出たリソースと AAP の状態を確認し、必要な不足分を AAP で確認・調整してから再度 Dry Run を実行します。一連の API 作成にはトランザクションがないため、途中作成されたリソースは残ります。
- 通知が表示されない場合は、Mac サービスの監視開始後に AAP から通知 Job を起動したか、Job が成功し `demo_vulnerability_event` を出力したかを確認します。Dry Run で Project の同期 Revision と通知テンプレートの差分を照合できます。
- 初回 SCM 同期が失敗した場合は AAP の Project の同期結果を確認します。手動で同期を完了すれば、次回実行では一致する Project を再利用できます。

## 復元後の確認とデモ後の停止

1. AAP で Project の同期結果、各 Job Template の Inventory・Credential・Execution Environment、各 RHEL テンプレートの `apply_patch: false` を確認します。
2. 統合用 Workflow の Check → Apply → Verify と、手動用 Workflow の Approval ノードを確認します。
3. 動作確認が必要な場合は、手動で `RHEL-Patch-Check` と `RHEL-Slack-Notification` を個別に実行します。RHEL に接続する前に、対象ホスト、SSH 権限、yum の利用可否、EE と管理対象の Python の互換性を確認します。
4. デモ終了時に手動で起動したジョブやワークフローが残っていれば、AAP の Jobs 画面からキャンセルします。デモ専用の OAuth トークンや Slack Webhook が不要になった場合は、各サービスで失効させます。

## ローカル検証

```zsh
shellcheck restore-demo.sh
bash -n restore-demo.sh
python -B -m unittest discover -s rhel-patch-demo-restore -v
ansible-playbook -i localhost, rhel-patch-demo-restore/restore_aap.yml
ansible-playbook -i localhost, --syntax-check rhel_patch.yml
ansible-playbook -i localhost, --syntax-check slack_notify.yml
```

## Lightspeed on Satellite 脆弱性通知機能

このリポジトリには、RHEL パッチデモに加えて、Lightspeed on Satellite (Technology Preview) を利用した脆弱性通知機能が含まれています。

### 主要コンポーネント

| コンポーネント | 説明 |
|---------------|------|
| `satellite_vulnerability.py` | Satellite Lightspeed APIから脆弱性情報を取得し、Satellite REST APIからパッチ適用可否を追加 |
| `slack_notify.py` | 脆弱性情報とパッチ適用可否をSlackに通知 |
| `satellite-vulnerability-report.yml` | AAP 2.4用Playbook |
| `setup-lightspeed.sh` | Lightspeed on-premises自動セットアップ |
| `setup-vulnerability-report.py` | AAP リソース自動作成 |

### 新規RHDP環境での推奨セットアップ手順

以下の手順は、2026年11月30日に新規RHDP環境（Satellite 6.18.3、AAP Controller 4.5.30、RHEL 7.9×3）で検証済みです。

**0. RHDP初回SSH接続の準備**（Macから実行）

   RHDPでは`.ssh/authorized_keys`が400（読み取り専用）の場合があります。
   
   ```bash
   # Mac上で実行
   # SSH公開鍵をRHDP踏み台（Bastion）に追加
   ./bootstrap-ssh.sh student@bastion-XXXXX.rhpds.opentlc.com
   
   # カスタム公開鍵を使用する場合
   ./bootstrap-ssh.sh -i ~/.ssh/id_ed25519.pub student@bastion-XXXXX.rhpds.opentlc.com
   ```

   このスクリプトは：
   - パスワード認証でSSH接続（1回のみ）
   - `authorized_keys`の権限を一時的に変更
   - 公開鍵を追加（重複防止）
   - 元の権限に復元
   - パスワード不要の接続を検証

1. **lightspeed.env設定ファイルの作成**（Macから実行）

   ```bash
   # Mac上で実行
   # 新規環境の場合
   cp config/lightspeed.env.example lightspeed.env
   
   # 既存のlightspeed.envがある場合は上書きせず、以下を編集
   vi lightspeed.env
   ```

   設定例（RHDP環境）:
   ```bash
   # 踏み台（Bastion）接続情報
   BASTION_USER="student"
   BASTION_HOST="bastion-XXXXX.rhpds.opentlc.com"
   BASTION_PORT="22"
   
   # Satellite接続情報（踏み台経由）
   SATELLITE_USER="ec2-user"
   SATELLITE_HOST="satellite"
   
   # 複数ホストへのInsights Client設定
   INSIGHTS_INSTALL_HOSTS="node1 node2 node3"
   INSIGHTS_REGISTER_HOSTS="node1 node2"  # node3はELS検証用のため登録対象外
   INSIGHTS_SSH_USER="ec2-user"
   INSIGHTS_HOST_DOMAIN="example.com"
   ```

   **注意**: パスワード、トークンなどの秘密情報はこのファイルに保存しないでください。実行時に対話入力されます。

2. **Lightspeed on Satelliteのセットアップ**（Macから実行）

   ```bash
   # Mac上で実行
   # 事前チェック（SSH接続、sudo、Satelliteバージョン、リソース確認）
   ./setup-lightspeed-simple.sh lightspeed.env precheck
   
   # 本実行（DNS設定、Registry認証、IoP インストール、VMaaS同期、Insights登録）
   ./setup-lightspeed-simple.sh lightspeed.env setup
   ```

   **実行時の対話入力**:
   - Red Hat Registry認証（ユーザー名、パスワード）
   
   **検証済み結果** (2026-11-30):
   - Satellite 6.18.3へのLightspeed on-premises導入
   - IoP コンテナ19個起動
   - node1〜node3への insights-client 3.1.9-1.el7_9 インストール
   - node1, node2 の Insights登録・データ送信
   - node3 の登録スキップ

3. **Satellite脆弱性API動作確認**（Macから実行）

   ```bash
   # Mac上で実行
   # 脆弱性データの取得確認（5-10分待機後）
   python3 satellite_vulnerability.py \
       --satellite-url https://satellite.example.com \
       --username admin \
       --password <password> \
       --organization-id 1 \
       --location-id 2 \
       --top 10
   ```

   **検証済み結果** (2026-11-30):
   - Satellite Lightspeed API による脆弱性情報取得成功

4. **AAPリソース復元（RHEL パッチデモ）**（Macから実行）

   ```bash
   # Mac上で実行
   # Dry-run
   ./restore-demo.sh --dry-run
   
   # 本実行
   ./restore-demo.sh
   ```

   **実行時の対話入力**:
   - AAP URL、OAuth トークン
   - Organization、Inventory、SSH Credential、Execution Environment
   - GitHub プロジェクト設定

   **検証済み結果** (2026-11-30):
   - AAP Controller 4.5.30 へのリソース復元成功
   - Project、Inventory、Job Template、Workflow 作成

5. **脆弱性レポートリソース復元**（Macから実行）

   ```bash
   # Mac上で実行
   # 必須環境変数
   export AAP_URL="https://aap.example.com"
   export AAP_TOKEN="your-oauth-token"
   
   # Satellite接続設定（オプション）
   export SATELLITE_URL="https://satellite.example.com"      # Lightspeed API接続先
   export SATELLITE_SSH_HOST="192.168.0.225"                 # SSH接続先（内部IP推奨）
   export SATELLITE_SSH_USER="ec2-user"                      # SSH接続ユーザー（デフォルト: ec2-user）
   export SATELLITE_USERNAME="admin"
   export SATELLITE_PASSWORD="your-password"
   export SATELLITE_ORGANIZATION_ID="1"
   export SATELLITE_LOCATION_ID="2"
   
   # Slack Webhook URL（オプション）
   export SLACK_WEBHOOK_URL="https://hooks.slack.com/services/..."
   
   # Dry-run
   python3 setup-vulnerability-report.py --dry-run
   
   # 本実行
   python3 setup-vulnerability-report.py
   ```

   **環境変数の説明**:
   - `AAP_URL`, `AAP_TOKEN`: AAP接続情報（必須）
   - `SATELLITE_URL`: Lightspeed API接続先（外部FQDN）
   - `SATELLITE_SSH_HOST`: SSH接続先（**オプション**）
     - 未設定時は`lightspeed.env`の踏み台経由で自動取得を試行
     - 自動取得に失敗した場合は対話的入力
     - 設定する場合は**内部IP推奨**（外部FQDNはタイムアウトする場合あり）
   - `SATELLITE_SSH_USER`: SSH接続ユーザー（デフォルト: ec2-user）
   - 未設定の環境変数は実行時に対話的入力

   **Satellite内部IP自動取得**:
   - `lightspeed.env`が存在し、踏み台SSH設定（BASTION_USER、BASTION_HOST、BASTION_PORT）が含まれる場合
   - 踏み台サーバー上でSatelliteの内部IPv4アドレスを自動取得:
     ```bash
     # Mac -> 踏み台サーバーへSSH接続し、以下を実行
     getent ahostsv4 satellite | awk 'NR==1 {print $1}'
     ```
   - 自動取得成功時は対話入力をスキップ
   - Dry-runでも自動取得を実行し、取得したIPアドレスを表示

   **実行時の対話入力**（環境変数未設定 & 自動取得失敗時）:
   - Satellite URL、ユーザー名、パスワード、Organization ID、Location ID
   - Satellite SSH hostname/IP（内部IP推奨）
   - Slack Webhook URL

   **検証済み結果** (2026-11-30):
   - 8つのAAPリソース作成成功
     - Satellite Lightspeed API Credential Type
     - Slack Incoming Webhook Credential Type
     - Satellite Lightspeed API Credential
     - Slack Incoming Webhook Credential
     - Satellite-Demo-Inventory
     - localhost / satellite hosts
     - RHEL-Vulnerability-Report Job Template
     - RHEL-Vulnerability-Diff Job Template（Survey付き）

6. **Slack通知動作確認**（AAP UIから実行）

   ```
   AAP UI > Templates > RHEL-Vulnerability-Report > Launch
   ```

   **検証済み結果** (2026-11-30):
   - Slack通知成功

### パッチ適用可否情報の表示（2026-11-30追加）

脆弱性情報に加えて、Satellite REST APIから各ホストのパッチ適用可否を取得し、Slack通知に表示します。

**追加情報**:
- **Content View**: ホストが割り当てられているContent View
- **Lifecycle Environment**: ホストが所属するLifecycle Environment
- **パッチ適用可否**: 各RHSAに対する適用可否
  - `適用可能`: Applicable=true、Installable=true
  - `現環境では適用不可`: Applicable=true、Installable=false（Content Viewに含まれているが、ホストの環境には未配布）
  - `該当Errataなし`: Applicable=false
  - `適用可否不明`: API取得失敗

**使用API**:
- `GET /api/v2/hosts?search=name = hostname` - Host ID取得
- `GET /api/v2/hosts/{id}/errata?include_applicable=true&search=errata_id = RHSA-...` - Errata状態取得

**実行例**:
```bash
# Content Viewでnode3を除外してデモ対象（node1, node2）のみ取得
python3 satellite_vulnerability.py \
    --satellite-url https://satellite.example.com \
    --username admin \
    --password <password> \
    --organization-id 1 \
    --location-id 2 \
    --cve CVE-2022-43552 \
    --content-view RHEL7-Patch-Demo
```

**Slack通知表示例**:
```
ホスト名　node1.example.com
OS　RHEL 7.9
ホストの RHSA　RHSA-2023:7743
Content View　RHEL7-Patch-Demo
Lifecycle Environment　RHEL7_QA

パッチ適用可否
  RHSA-2023:7743　現環境では適用不可
```

**注意事項**:
- Host ID は実行中にキャッシュされ、同一ホストへの重複APIアクセスを回避
- API取得失敗時は「適用可否不明」と表示され、エラーでは停止しない
- 既存の --content-view フィルターは維持され、指定したContent ViewのホストのみがSatellite REST API照会の対象

### シンプル版の特徴（setup-lightspeed-simple.sh）
   - 動作確認済みの手動手順をベースにした実装
   - 設定ファイル必須（対話入力は最小限）
   - エラー時は停止（複雑なリトライなし）
   - JSONレポートなし、ログは標準エラー出力
   - 再実行時の重複防止（DNS、Registry、IoP）
   - **複数ホスト対応**：Insights Client を複数のRHELホストに一括インストール・登録可能

   **複数ホスト設定例**（lightspeed.env）：
   ```bash
   # Insights Client を node1, node2, node3 にインストール
   INSIGHTS_INSTALL_HOSTS="node1 node2 node3"
   
   # node1, node2 のみ Satellite 経由で Insights に登録
   # (node3 はインストールのみ、登録はスキップ)
   INSIGHTS_REGISTER_HOSTS="node1 node2"
   
   # 管理対象ホストのSSHユーザーとドメイン
   INSIGHTS_SSH_USER="ec2-user"
   INSIGHTS_HOST_DOMAIN="example.com"
   ```

   後方互換性：既存の`NODE1_*`変数のみの設定でも動作します（単一ホストモード）

### 未検証事項

以下の機能は実装済みですが、実環境での動作確認は未完了です：

- **bootstrap-ssh.shによるSSH初期設定の自動化**: 手動でのSSH設定は検証済み、スクリプト実行は未検証
- **最新版setup-lightspeed-simple.shによる新規環境での全工程一括構築**: 個別フェーズは検証済み
- **node3の実際の未登録状態の確認**: 登録スキップロジックは実装済み
- **パッチ適用可否情報の取得と表示**: API実装完了、実環境での動作確認は未実施
- **ELS CVE検知**: ELS環境構築スクリプトは実装済み、実際のCVE増加は未確認
- **CVE通知とSlack承認フローの統合**: Slack通知は検証済み、パッチ適用承認フローは未統合
- **パッチ適用と結果通知**: 手動パッチ適用は可能、自動化は未検証
- **EDA連携**: 未実装
- **新規CVEの差分検知・定期実行**: 差分検知ロジックは未実装、Schedule設定は未検証

### Satellite Lightspeed API サポート上の注意事項

本ツールは**Satellite内部UI向けAPI**を使用しています。このAPIは：

- **Technology Preview**: 本番環境での使用は推奨されません
- **サポート対象外**: Red Hat サポートの対象外です
- **互換性保証なし**: Satelliteのアップグレードで予告なく変更される可能性があります
- **代替API**: 将来的にPublic APIが提供される可能性があります

詳細は [docs/satellite-vulnerability.md](docs/satellite-vulnerability.md) を参照してください。

   **既存版（詳細な事前チェック・検証が必要な場合）:**

   ```bash
   # 詳細なdry-run（全工程の実行計画表示）
   ./setup-lightspeed.sh --dry-run --config lightspeed.env
   
   # 本実行（JSON形式レポート生成）
   ./setup-lightspeed.sh --config lightspeed.env
   ```

   既存版の特徴：
   - 詳細な事前チェック（11項目）とJSON形式レポート
   - 複数の実行モード（full/satellite-only/client-only/verify）
   - 豊富なエラーハンドリングとリトライ機構

### Job Template の主要パラメータ

RHEL-Vulnerability-Report Job Template の Extra Variables:

- `vulnerability_cve`: 特定のCVE ID（空=top Nモード）
- `vulnerability_top`: 上位N件（デフォルト: 10）
- `vulnerability_date_filter`: none / first_detected / public_date
- `vulnerability_lookback_days`: 遡り日数（デフォルト: 7）
- `vulnerability_send_slack`: Slack実送信（デフォルト: false）

### ドキュメント

- [AAP統合ガイド](docs/AAP_INTEGRATION_GUIDE.md) - AAP 2.4への統合手順
- [複数CVE通知](docs/MULTI_CVE_NOTIFICATION.md) - 複数CVE通知機能の実装
- [期間指定通知](docs/DATE_FILTER_IMPLEMENTATION.md) - 期間指定フィルター機能
- [Lightspeedセットアップ](docs/lightspeed-setup.md) - Lightspeed on-premises構築手順
- [Satellite脆弱性取得](docs/satellite-vulnerability.md) - API仕様と実装詳細
- [ELS検証レポート](docs/els-vulnerability-investigation.md) - RHEL 7 ELS脆弱性評価の検証

### テスト

```bash
# Python単体テスト
python3 -m unittest discover -s satellite-vulnerability/tests -q

# Playbookテスト
./tests/test-vulnerability-report-playbook.sh

# 構文チェック
ansible-playbook satellite-vulnerability-report.yml --syntax-check
python3 -m py_compile satellite_vulnerability.py slack_notify.py
```

### 未実装・未検証機能

以下の機能は未実装または未検証です:

⏳ **EDA統合**: Event-Driven Automationとの連携  
⏳ **差分通知**: 前回取得結果との差分検知  
⏳ **定期実行**: AAP Schedulerによる定期実行

## RHEL 7 ELS Demo環境再構築

新規RHDPデプロイメントから、Satellite Lightspeed + RHEL 7 ELS (Extended Life Cycle Support) デモ環境を再構築するスクリプトです。

### 概要

- **対象**: Satellite 6.18.3以降、RHEL 7.9ホスト
- **目的**: ELSリポジトリ有効化による脆弱性検出数の増加をデモ
- **実測結果**: ベースライン40件 → ELS有効化後323件（2026年CVE: 283件）

### 使用方法

```bash
# 設定ファイル作成
cp config/els-demo.env.example els-demo.env
vi els-demo.env

# Dry-run
./rebuild-els-demo.sh --dry-run

# フル再構築（ベースライン取得 + ELS有効化）
./rebuild-els-demo.sh

# ステップ実行
./rebuild-els-demo.sh --baseline      # ベースライン構築
./rebuild-els-demo.sh --enable-els    # ELS有効化と再評価
./rebuild-els-demo.sh --rollback-grouper  # Grouperデモ設定削除
```

### 主要機能

**ベースライン構築（`--baseline`）:**
1. ✅ Satellite IoP検証と自動構築（未インストール時）
2. ✅ Insights Client全ノードセットアップ（インストール、設定、登録、初回送信）
3. ✅ ELSリポジトリ同期（Satelliteのみ、ノードでは未有効化）
4. ✅ RHEL7-ELS Content View作成（node3は未割り当て）
5. ✅ Grouper最適化無効化（デモ専用、明示的警告表示）
6. ✅ VMaaS同期（ログ確認による完了判定）
7. ✅ Insights再送信と評価待機
8. ✅ ベースラインCVE全件取得（complete検証）

**ELS有効化（`--enable-els`、実機検証済み順序）:**
1. ✅ node3をELS Content Viewに割り当て
2. ✅ node3でELSリポジトリ有効化
3. ✅ VMaaS同期（Insights送信前に実行）
4. ✅ Grouper設定確認
5. ✅ Insights送信と評価完了待機（ログ監視）
6. ✅ ELS CVE全件取得と比較

### ドキュメント

- [ELS Demo再構築ガイド](docs/els-demo-rebuild.md) - 詳細手順と検証方法
- [ELS検証レポート](docs/els-vulnerability-investigation.md) - 根本原因分析と実測結果

### 注意事項

**Grouperデモ設定**: このスクリプトは、Grouperの最適化ロジックを無効化する設定（`DISABLE_OPTIMISATION=True`）を適用します。これはデモ環境専用の設定であり、本番環境には推奨されません。デモ終了後は `--rollback-grouper` で元に戻してください。

**未検証事項**: 以下は実環境でのテストが必要です（詳細は[ELS Demo再構築ガイド](docs/els-demo-rebuild.md#unverified-items-requiring-real-environment-testing)参照）：
- 脆弱性評価完了の検出（Evaluatorサービス名、Inventory UUID、完了判定）
- VMaaS同期完了の判定（UTC時刻、ログフォーマット、Webappリロード）
- Grouper設定の状態検出とロールバック検証
- SSH経由の複雑なコマンド実行

**setup-lightspeed.sh 既知の制限事項**:
- Phase 1 (precheck): 修正完了（参照系コマンドはdry-runでも実行、数値検証追加）
- Phase 2以降: 一部のスクリプトで参照系と変更系の分離が未完了
  - setup-satellite.sh: DNS設定、Registry認証、コンテナ操作、satellite-installer
  - setup-insights-client.sh: insights-client インストール・登録
  - sync-vulnerability.sh: VMaaS同期、Hammer設定
  - verify.sh: 検証ロジック
- 次回実環境テスト後に完全対応予定  
⏳ **Workflow統合**: 承認フローとパッチ適用の統合  
⏳ **ELS CVE検知**: RHEL 7 ELS環境での脆弱性評価（制限事項あり、[ELS検証レポート](docs/els-vulnerability-investigation.md)参照）

## Satelliteパッチ適用デモ環境構築

Content Viewの昇格を契機として、EDAとAAPによるパッチ適用を実演するための初期環境を構築するスクリプトです。

**重要**: このスクリプトは**新規RHDP環境専用**です。既存環境や部分構築済み環境には対応していません。

### 概要

- **対象**: Satellite 6.18.3以降、RHEL 7.9ホスト（新規RHDP環境）
- **目的**: QAへのCV昇格とnode1へのパッチ適用デモ（EDA/AAP連携）
- **対象RHSA**: RHSA-2023:7743 (CVE-2022-43552)
- **対象RPM**: curl, libcurl
- **構成**: 修正前CV (Dev/QA/Prod) + 修正後CV (Devのみ)
- **デモ範囲**: QA昇格 → node1パッチ適用のみ（Prod/node2は将来拡張用）

### 使用方法

```bash
# Mac上で実行
# Dry-run（実行計画の確認）
./setup-patch-demo.sh lightspeed.env dry-run

# 本実行（Satellite環境構築）
./setup-patch-demo.sh lightspeed.env
./setup-patch-demo.sh  # lightspeed.envがデフォルト
```

### 構築内容

**Content View: RHEL7-Patch-Demo**

1. **修正前バージョン（Pre-patch）**:
   - RHSA-2023:7743を除外するErratum Filterを作成
   - Publish（curl 7.29.0-59.el7_9.1 = 修正前）
   - **Dev/QA/Prodへ昇格**
   - node1 → RHEL7_QA/RHEL7-Patch-Demo
   - node2 → RHEL7_Prod/RHEL7-Patch-Demo（将来のProdデモ用）

2. **修正後バージョン（Post-patch）**:
   - Erratum Filterを削除
   - Publish（curl 7.29.0-59.el7_9.2 = 修正後）
   - **Devのみへ昇格**（QAは修正前のまま、Prodは対象外）

**デモシナリオ（今回の範囲: QA昇格 → node1パッチ適用）**:
1. 修正後CVをQAへPromote → Satellite Webhook発火
2. EDA Event Sourceが検知
3. EDA Rulebookがnode1向けパッチ適用Job Templateを起動
4. node1でパッチ適用・検証成功

**将来拡張（Prod昇格 → node2パッチ適用）**:
5. 成功後、修正後CVをProdへPromote → Webhook発火
6. node2向けパッチ適用Job Template起動
7. node2でパッチ適用

### 前提条件

- Satellite 6.18.3以降
- RHEL 7.9
- 既存Content View: RHEL7（リポジトリのソース）
- Lifecycle Environment: RHEL7_Dev, RHEL7_QA, RHEL7_Prod
- ホスト: node1.example.com, node2.example.com
- lightspeed.env設定済み（BASTION_*, SATELLITE_*, INSIGHTS_* 変数）

### 構築後の状態

```
Content View: RHEL7-Patch-Demo
├─ Version 1 (Pre-patch, RHSA-2023:7743除外)
│   ├─ RHEL7_Dev
│   └─ RHEL7_QA   ← node1 (curl 7.29.0-59.el7_9.1)
└─ Version 2 (Post-patch, RHSA-2023:7743含む)
    └─ RHEL7_Dev

ホスト割り当て（今回のデモ用設定）:
  node1 → RHEL7_QA/RHEL7-Patch-Demo (デモ対象)
  node2 → RHEL7_Prod/RHEL7-Patch-Demo (将来拡張用、今回は操作なし)
```

**検証方法**:
```bash
# node1, node2で確認
rpm -q curl
# → curl-7.29.0-59.el7_9.1.x86_64 (修正前)

# 利用可能なアドバイザリー確認
yum updateinfo list available | grep RHSA-2023:7743
# → 表示されない（Applicable but not Installable）
```

### 今回の対象外

**Satellite環境構築範囲外**:
- EDA実行環境の構築
- EDA Rulebook・Event Sourceの実装
- Satellite Webhookの設定
- パッチの実適用（yum update）
- デモ実行後のリセット処理

## Content View昇格機能（AAP GUI統合）

AAP GUIからSatellite Content Viewを昇格させる機能です。Satellite GUIから昇格した場合もAAP GUIから昇格した場合も、既存のWebhook → ansible-rulebook → AAP Workflowによる自動パッチ適用が実行されます。

### 新規Job Template

| 名前 | 説明 |
|------|------|
| `RHEL-Content-View-Promote` | Satellite Content ViewのLifecycle Environment昇格 |

### 主な機能

- **Survey対応**: Content View、Version、Lifecycle Environment、実行モードを指定
- **安全性**:
  - デフォルトはdry-run
  - QA環境への昇格のみ許可（Production誤昇格防止）
  - 既に昇格済みの場合は自動スキップ（冪等性）
  - タスク完了確認と実際の昇格結果を再検証
- **Webhook連携**: 昇格完了後、Satellite WebhookがEDA Patch Workflowを自動起動
- **認証情報保護**: API呼び出しに`no_log: true`を使用

### セットアップ

```bash
# AAP OAuth トークンを環境変数に設定
export AAP_URL="https://your-aap-server.example.com"
export AAP_TOKEN="your-oauth-token"

# Dry-run（作成内容の確認）
./setup-content-view-promote.py --dry-run

# Job TemplateとSurveyを作成
./setup-content-view-promote.py
```

### 使用方法

1. AAP GUIで `RHEL-Content-View-Promote` Job Templateを開く
2. Surveyで以下を指定:
   - Content View名: `RHEL7-Patch-Demo`（固定）
   - Content View Version: `4.0`（固定）
   - 昇格先Lifecycle Environment: `RHEL7_QA`（QAのみ許可）
   - 実行モード: `dry-run`（確認のみ）または `promote`（実際に昇格）
3. Launchを実行
4. 昇格成功後、Satellite WebhookがEDA Patch Workflowを自動起動

**注意**: このJobはPatch Workflowを直接起動しません。Satellite Webhookを経由してansible-rulebookが起動します。

### API仕様確認

実環境でのAPI仕様確認用curlコマンドは [docs/satellite-content-view-api.md](docs/satellite-content-view-api.md) を参照してください。

**デモ範囲外（将来拡張）**:
- Prod環境への昇格（RHEL7_Prodは今回対象外）
- node2へのパッチ適用（将来拡張用）

### 重要な注意事項

**新規環境専用**:
- このスクリプトは**新規RHDP環境からの構築のみ**対応
- RHEL7-Patch-Demo Content Viewが既存の場合は停止
- 部分構築済み環境や手動構築済み環境には非対応
- 既存環境の自動修復機能はなし

**未検証**:
- 個別の手動Hammerコマンドは実環境で検証済み
- **スクリプトによる一括構築は未検証**
- 次回の新規RHDP環境で実環境検証予定

**前提条件**:
- node1, node2のcurl/libcurlが7.29.0-59.el7_9.1であること
- パッチ適用済みの環境では実行しないこと

**既存環境の保護**:
- 既存のRHEL7 Content Viewは読取のみ（変更なし）
- node3は操作対象外
- RPMの更新・削除・ダウングレードは実施しません
- ELSリポジトリは追加しません

## CVE差分検知・Slack通知（AAP Job Template）

新規CVEの自動検知とSlack通知をAAP Job Templateから実行できます。

### 概要

- **対象**: Satellite 6.18.3以降、Content View単位でのCVE管理
- **目的**: 新規CVE検出時の自動通知（デモ・運用両対応）
- **Job Template**: RHEL-Vulnerability-Diff
- **ベースライン保存先**: Satellite上の `/var/lib/rhel-patch-demo/baseline/`
- **実行モード**: initialize（初期化）、detect（検知・通知）、simulate（デモ用）

### 機能

**CVE差分検知**:
1. Content Viewに影響する全CVE一覧を取得
2. ベースライン（前回のCVE一覧）と比較
3. 新規検出CVEを重要度・CVSSでランキング
4. 上位10件（設定可能）の詳細情報とパッチ適用可否を取得
5. Slack通知（TOP10形式）
6. 通知成功後にベースライン更新

**ベースライン管理**:
- Satellite上の永続化領域に保存（Job実行間で共有）
- Satellite/Organization/Content View単位で管理
- API取得失敗時は更新しない（データ整合性保護）

**デモ対応**:
- simulateモード: 特定CVEを除外してベースライン保存
- 次回detectで除外CVEが「新規検出」として通知される
- 実データと模擬検知を区別可能

### 実行モード

**initialize（ベースライン初期化）**:
```
用途: 初回実行時、またはベースラインリセット
処理: 現在の全CVEでベースライン作成
通知: なし
```

**detect（差分検知・通知）**:
```
用途: 定期実行、新規CVE検出
処理: 
  1. ベースラインがない場合: initializeに自動切替
  2. 新規CVEがない場合: 通知スキップ
  3. 新規CVEあり: TOP10をSlack通知→ベースライン更新
通知: あり（新規CVE検出時のみ）
ベースライン更新: Slack通知成功後のみ
```

**simulate（デモ用CVE除外）**:
```
用途: デモシナリオ作成
処理: 指定CVEを除外してベースライン保存
通知: なし
例: CVE-2022-43552を除外
次回detect: CVE-2022-43552が「新規検出」として通知
```

### AAP Job Template設定

**Satellite-Demo-Inventory**:
- localhost: Python実行環境
- satellite: ベースライン保存先

**Credentials**:
- Satellite Lightspeed API
- Slack Incoming Webhook
- Workshop Credential（Satellite SSH接続）

**Survey（起動時選択）**:
- 実行モード: detect / initialize / simulate
- Content View: RHEL7-Patch-Demo（デフォルト）
- 通知CVE件数: 10（デフォルト）
- Slack通知実行: false / true
- 除外CVE: デモ用（カンマ区切り）

**Job Settings**:
- 並列実行: 無効（ベースライン競合防止）
- become: 有効（Satellite上のファイル操作に必要）

### 使用例

**初回実行（ベースライン作成）**:
```
AAP UI > Templates > RHEL-Vulnerability-Diff > Launch
Survey:
  - 実行モード: initialize
  - Content View: RHEL7-Patch-Demo
  - Slack通知実行: false

結果: ベースライン作成、通知なし
```

**定期実行（新規CVE検知）**:
```
Survey:
  - 実行モード: detect
  - Content View: RHEL7-Patch-Demo
  - Slack通知実行: true

結果: 
  - 新規CVEあり: TOP10をSlack通知、ベースライン更新
  - 新規CVEなし: 通知なし、ベースライン維持
```

**デモシナリオ（新規CVE模擬）**:
```
1. simulateモードで特定CVEを除外
   Survey:
     - 実行モード: simulate
     - Content View: RHEL7-Patch-Demo
     - 除外CVE: CVE-2022-43552
   結果: CVE-2022-43552を除外したベースライン保存

2. detectモードで実行
   Survey:
     - 実行モード: detect
     - Content View: RHEL7-Patch-Demo
     - Slack通知実行: true
   結果: CVE-2022-43552が新規検出として通知

3. initializeモードでリセット
   Survey:
     - 実行モード: initialize
   結果: 全CVEでベースライン再作成
```

### セットアップ手順

**1. Inventory作成**（AAP UIまたはsetup script）:
```bash
# setup scriptで自動作成（将来実装）
python3 setup-vulnerability-report.py

# または手動作成
AAP UI > Inventories > Add
  Name: Satellite-Demo-Inventory
  Hosts:
    - localhost (ansible_connection=local)
    - satellite (ansible_host=satellite.example.com, Workshop Credential)
```

**2. ベースライン保存先ディレクトリ作成**（Satellite上で実行）:
```bash
# Satellite serverで実行
sudo mkdir -p /var/lib/rhel-patch-demo/baseline
sudo chmod 755 /var/lib/rhel-patch-demo/baseline
```

**3. Job Template作成**（AAP UIまたはsetup script）:
```bash
# setup scriptで自動作成（将来実装）
python3 setup-vulnerability-report.py

# または手動作成
AAP UI > Templates > Add job template
  (aap-resources/job-templates/rhel-vulnerability-diff.ymlを参照)
```

**4. 初回実行**（ベースライン作成）:
```
AAP UI > Templates > RHEL-Vulnerability-Diff > Launch
Survey: 実行モード = initialize
```

### Slack通知形式

TOP10モードと同じ形式で通知：
```
Lightspeed on Satellite 脆弱性レポート | 上位 2 件

データソース　Lightspeed on Satellite
フィルター条件
Content View: RHEL7-Patch-Demo

*CVE-2022-43552*
重要度: Low　CVSS: 5.9
影響ホスト数: 3 台 → 絞り込み後: 2 台
影響ホスト: node1.example.com (RHEL7_QA): 適用不可, node2.example.com (RHEL7_Prod): 適用不可
対応 RHSA: RHSA-2023:7743
```

差分検知メタデータ（ログに記録、通知には非表示）:
```
diff_detection:
  baseline_cve_count: 45
  current_cve_count: 47
  new_cve_count: 2
  notification_cve_count: 2
```

### 制約と注意事項

**ベースライン保存先**:
- Satellite上の `/var/lib/rhel-patch-demo/baseline/` に保存
- Job実行間で永続化（AAP Project/EE外）
- Satellite削除・再構築時にクリア
- 手動削除可能（initializeで再作成）

**並列実行禁止**:
- Job Templateで `allow_simultaneous: false` 設定
- ベースラインの競合を防止

**ベースライン更新条件**:
- API取得が完全（`complete: true`）
- Slack通知成功（`vulnerability_send_slack: true`の場合）
- detectモードかつdry-runでない場合

**未実装機能**:
- AAP Scheduler連携（手動実行のみ）
- EDA/Webhook連携
- 複数Content Viewの同時管理
- ベースライン履歴管理

### トラブルシューティング

**ベースラインが見つからない**:
```
原因: 初回実行またはファイル削除
対処: initializeモードで実行
```

**並列実行エラー**:
```
原因: allow_simultaneous: false設定
対処: 前回Jobの完了を待つ
```

**Satellite SSH接続失敗**:
```
原因: Workshop Credentialの設定不足
対処: 
  1. Inventoryでsatellite hostのansible_host設定確認
  2. Workshop CredentialのSSH鍵確認
  3. 手動SSH接続テスト: ssh -i <key> ec2-user@satellite
```

**ベースライン更新されない**:
```
原因: API取得失敗、Slack送信失敗、dry-runモード
対処:
  1. ログで`complete: false`を確認
  2. Slack Webhook URLの確認
  3. vulnerability_send_slack: trueを確認
```

## EDA起点の自動パッチ適用ワークフロー

Event-Driven Ansible (EDA)と連携したセキュリティパッチ自動適用ワークフローを提供します。

### 概要

- **トリガー**: Satellite Content View昇格イベント（ansible-rulebookで検知）
- **対象環境**: RHEL7-Patch-Demo / RHEL7_QA
- **対象ホスト**: node1.example.com（パッチ適用）、node2.example.com（検証のみ）
- **対象RHSA**: RHSA-2023:7743（curl/libcurl脆弱性）
- **ワークフロー**: Check → Apply → Verify

### ワークフロー構成

**RHEL-Patch-EDA-Workflow**:

1. **Check**（RHEL-EDA-Patch-Check）
   - node1とnode2の両方から適用前RPMバージョン取得
   - Satellite REST APIでnode1のContent View/Lifecycle Environment確認
   - 対象RHSAのInstallable状態確認
   - 検証データをset_statsで後続Jobに引き継ぎ

2. **Apply**（RHEL-EDA-Patch-Apply）
   - node1のみを対象（node2は除外）
   - Check成功時のartifact存在確認
   - 対象環境・RHSA・Installableを再確認
   - `yum -y update-minimal --advisory=RHSA-2023:7743`実行
   - デフォルト: `apply_patch: false`（dry-run）

3. **Verify**（RHEL-EDA-Patch-Verify）
   - node1のRPMバージョン更新確認（期待バージョンと照合）
   - node2のRPMバージョン未変更確認
   - dry-run時は実パッチ適用を前提としない判定

### セットアップ

```bash
# 必須環境変数
export AAP_URL="https://aap.example.com"
export AAP_TOKEN="your-oauth-token"

# Dry-run
./setup-eda-patch-workflow.py --dry-run

# 本実行
./setup-eda-patch-workflow.py
```

**作成されるリソース**:
- Job Template 3個（Check / Apply / Verify）
- Workflow 1個（RHEL-Patch-EDA-Workflow）

**前提条件**:
- Project: RHEL-Patch-Demo（同期済み）
- Inventory: Workshop Inventory
- Credentials: Workshop Credential, Satellite Lightspeed API
- Execution Environment: Default execution environment

### 使用方法

**AAP GUIから手動実行**:
```
AAP UI > Templates > RHEL-Patch-EDA-Workflow > Launch
```

**dry-run（デフォルト）**:
- `apply_patch: false`
- パッチ適用をスキップ、検証処理も実パッチ適用を前提としない

**実パッチ適用**:
- extra_varsで`apply_patch: true`を設定
- Applyフェーズで実際のyum updateを実行
- Verifyフェーズで期待バージョンへの更新を確認

**EDAから自動起動**:
- ansible-rulebookがSatellite Content View昇格イベントを検知
- Workflow自動起動（次のステップで実装予定）

### 安全性機能

**多段階検証**:
- Check成功時のartifact存在チェック
- Apply直前の対象環境・RHSA・Installable再確認
- Verify時の期待バージョン照合

**対象ホスト制限**:
- Job Templateの`limit`設定
- Playbook内のinventory_hostname確認
- node2への誤ったパッチ適用を防止

**デフォルトdry-run**:
- `apply_patch: false`をデフォルト設定
- 明示的に`true`設定しない限り実パッチ適用なし

### 使用Satellite API

- `GET /api/v2/hosts?search=name%20%3D%20{hostname}`
  - Host ID、Content View、Lifecycle Environment取得
- `GET /api/v2/hosts/{id}/errata?include_applicable=true&search=errata_id%20%3D%20{RHSA}`
  - Errata installable状態取得

### トラブルシューティング

**Check失敗: Content View不一致**:
```
原因: node1が期待するContent Viewに属していない
対処: Satellite UIでnode1のContent View割り当てを確認
```

**Check失敗: RHSA not installable**:
```
原因: Content Viewに対象RHSAが含まれていない、または既に適用済み
対処:
  1. Satellite UIでContent View内のErrataを確認
  2. node1で rpm -q curl libcurl を確認（既に更新済みか）
  3. Content View昇格が正しく実行されたか確認
```

**Apply失敗: Check artifact not found**:
```
原因: Workflow実行でCheckフェーズが失敗またはスキップされた
対処: CheckフェーズのJob出力を確認
```

**Verify失敗: node2 RPM changed**:
```
原因: node2に誤ってパッチが適用された（重大な問題）
対処:
  1. Applyフェーズのlimit設定を確認
  2. Inventoryのホスト一覧を確認
  3. 手動でnode2のRPMバージョンを確認
```

### EDA Rulebook環境構築

OSS ansible-rulebook環境をansible-1サーバー上に構築し、Satellite Webhook経由でAAP Workflowを自動起動します。

#### 概要

- **対象サーバー**: ansible-1（Bastion兼AAP Controller）
- **実装**: OSS ansible-rulebook 1.3.2
- **トリガー**: Satellite Content View昇格Webhook
- **アクション**: AAP Patch Workflow自動起動

#### セットアップ（新規RHDP環境）

**重要**: 既存のansible-rulebook稼働環境では、setup/deploy実行前に必ず停止してください。

**1. 事前確認（precheck）**:
```bash
# Mac上で実行
./setup-eda-rulebook.sh lightspeed.env precheck
```

確認項目:
- ansible-1へのSSH接続（必須）
- RHEL 9確認（必須）
- Python 3.11、Java 17（未導入の場合はsetupでインストール）
- 既存EDA環境の有無（再利用可能）
- ansible-rulebookプロセス状態（稼働中の場合は停止が必要）

**2. ansible-rulebook環境構築（setup）**:
```bash
# Mac上で実行
# ansible-rulebook稼働中の場合は事前に停止すること
./setup-eda-rulebook.sh lightspeed.env setup

# Dry-run（実際の変更なし）
DRY_RUN=true ./setup-eda-rulebook.sh lightspeed.env setup
```

インストール内容:
- Python 3.11、pip、Java 17 OpenJDK
- Python仮想環境（~/eda-demo/venv、既存は再利用）
- ansible-core 2.19.15
- ansible-rulebook 1.3.2
- ansible-runner
- ansible.eda 2.13.0 Collection

**3. Rulebook配置（deploy）**:
```bash
# Mac上で実行
# ansible-rulebook稼働中の場合は事前に停止すること

# Satellite認証情報を環境変数で指定（推奨）
export SATELLITE_URL='https://satellite.example.com'
export SATELLITE_USERNAME='admin'
export SATELLITE_PASSWORD='your-password'
./setup-eda-rulebook.sh lightspeed.env deploy

# または対話入力
./setup-eda-rulebook.sh lightspeed.env deploy
```

配置内容と動的設定:
- Rulebook（~/eda-demo/satellite-promote.yml）
- **Organization ID**: Satellite APIから自動取得
- **Content View ID**: RHEL7-Patch-DemoのIDを自動取得
- **Webhook受信IP**: ansible-1の内部IP自動検出（Satelliteへのルーティング情報から取得）
- 管理スクリプト（~/eda-demo/manage-rulebook.sh）
- 既存Rulebookの上書き確認あり

#### Rulebook起動・停止

**ansible-1上での操作**:
```bash
# ansible-1にSSH接続
ssh -p <port> <user>@<ansible-1-host>

# 環境変数設定（必須）
export AAP_URL='https://your-aap-controller-url'
export AAP_TOKEN='your-aap-oauth-token'
export WEBHOOK_TOKEN='your-webhook-secret-token'

# Rulebook起動
cd ~/eda-demo
./manage-rulebook.sh start

# 状態確認（プロセス、ポート5000、ログ）
./manage-rulebook.sh status

# ログ確認
./manage-rulebook.sh logs

# 停止
./manage-rulebook.sh stop

# 再起動
./manage-rulebook.sh restart
```

**セキュリティ**:
- AAP_TOKENは環境変数EDA_CONTROLLER_TOKENとして安全に渡されます（CLIには表示されません）
- WEBHOOK_TOKENはwebhook_tokenに変換されてRulebookで使用されます
- ログファイル（ansible-rulebook.log）のアクセス権限は600に制限されます

**起動確認**:
- プロセスがRulebook（satellite-promote.yml）を実行していることを確認
- TCP 5000がLISTEN状態であることを確認（最大30秒ポーリング）
- ポート5000が既に使用中の場合は起動しません
- 起動失敗時はログファイル最終20行を表示

#### Rulebook設定

**イベント条件**:
- Satellite Webhook: Content View昇格成功
- Content View名: RHEL7-Patch-Demo
- 昇格先環境: RHEL7_QA のみ
- タスク結果: success
- タスク状態: stopped

**アクション**:
- AAP Workflow起動: RHEL-Patch-EDA-Workflow
- Organization: Default
- extra_vars: apply_patch=true

#### Satellite Webhook設定

**自動化スクリプト**:
```bash
# 環境変数設定
export SATELLITE_URL='https://satellite.example.com'
export SATELLITE_USERNAME='admin'
export SATELLITE_PASSWORD='password'
export WEBHOOK_TOKEN='your-webhook-secret-token'

# Webhook設定自動化
./setup-satellite-webhook.py lightspeed.env

# Dry-run
./setup-satellite-webhook.py lightspeed.env --dry-run
```

**作成されるリソース**:
1. Webhook Template: `Katello Promote JSON`
   - JSON payload生成（Content View ID、Organization ID等）
   - Default Organization、Default Locationに配置

2. Webhook: `EDA-Content-View-Promote`
   - イベント: Content View昇格成功
   - URL: `http://<ansible-1-ip>:5000/endpoint`
   - 認証: Bearer Token
   - HTTPメソッド: POST
   - Content-Type: application/json

**動作**:
- 既存リソースがない場合は新規作成
- 既存リソースに差分がある場合は更新
- 設定が一致している場合はskip
- ansible-1内部IPは自動取得
- Organization/Location IDは動的取得

**セキュリティ**:
- Webhook TokenをGitHubやログに保存しない
- 環境変数または対話入力で指定
- HTTP HeadersはJSON文字列形式で安全に受け渡し

#### 注意事項

**セキュリティ**:
- AAP Token、Webhook TokenをGitHubに保存しない
- Tokenはログに出力されない
- 環境変数での受け渡しを推奨

**運用**:
- ansible-rulebook停止中のWebhookは受信されない（再送なし）
- デモリセット時はansible-rulebook手動停止が必要
- 二重起動防止機能あり
- PIDファイルでプロセス管理

**トラブルシューティング**:
- ログファイル: `~/eda-demo/ansible-rulebook.log`
- Webhookポート: TCP 5000がLISTENしているか確認
- AAP接続: `--controller-ssl-verify no`使用（自己署名証明書対応）

## デモ環境リセット機能（EDAパッチ適用デモ用）

EDA起点のパッチ適用デモ環境を初期状態（Content View v3.0、RPM修正前バージョン）にリセットする機能です。

### 概要

- **対象**: パッチ適用デモ環境（RHEL7-Patch-Demo）
- **目的**: デモを繰り返し実行するための環境リセット
- **対象ホスト**: node1.example.com のみ
- **実行方法**: AAP GUIからJob Template実行
- **安全性**: dry-runデフォルト、idempotent設計

### リセット内容

**1. Content View Version 3.0 を QA に昇格**:
- バージョン: 3.0（RHSA-2023:7743除外、curl 7.29.0-59.el7_9.1）
- 昇格先: RHEL7_QA
- 昇格方法: `force: true`（Lifecycle Environment順序を無視）
- Dev/Prodは変更なし

**2. node1のRPMをダウングレード**:
- curl: 7.29.0-59.el7_9.2 → 7.29.0-59.el7_9.1
- libcurl: 7.29.0-59.el7_9.2 → 7.29.0-59.el7_9.1
- 既に旧バージョンの場合はスキップ（idempotent）

**3. Satellite/Lightspeed パッケージ情報更新**:
- subscription-manager refresh
- insights-client

**4. RHSA状態検証**:
- Satellite REST API（`GET /api/v2/hosts/:id/errata`）でRHSA-2023:7743確認
- 期待状態: Applicable=true、Installable=false

### 重要な注意事項

**⚠️ ansible-rulebook の手動操作が必須**

現在のEDA Rulebookは**Content View Versionをフィルターしていません**。リセット実行時にQA昇格イベントが発生すると、パッチ適用Workflowが誤って起動されます。

**リセット前**: ansible-rulebookを手動停止
```bash
# ansible-1サーバー上で実行
# rulebook実行中のプロセスを停止（Ctrl+Cまたはkill）
```

**リセット後**: ansible-rulebookを手動再起動
```bash
# ansible-1サーバー上で実行
# rulebookを再起動
```

**将来対応（現在未実装）**:
- Rulebookにバージョン判定条件を追加（例: version >= 4.0 の場合のみWorkflow起動）
- リセット昇格（v3.0）ではWorkflowをトリガーしない

### セットアップ

```bash
# 必須環境変数
export AAP_URL="https://aap.example.com"
export AAP_TOKEN="your-oauth-token"

# Dry-run
./setup-patch-demo-reset.py --dry-run

# Job TemplateとSurveyを作成
./setup-patch-demo-reset.py
```

**作成されるリソース**:
- Job Template: RHEL-Patch-Demo-Reset
- Survey: 実行モード選択（dry-run / reset）

**前提条件**:
- Project: RHEL-Patch-Demo（同期済み）
- Inventory: Workshop Inventory
- Credentials: Workshop Credential, Satellite Lightspeed API
- Execution Environment: Default execution environment
- ansible-rulebook: **手動停止済み**

### 使用方法

**1. ansible-rulebookを手動停止**（リセット前）:
```bash
# ansible-1サーバーで実行
# 実行中のrulebookプロセスを停止
ps aux | grep ansible-rulebook
kill <pid>  # またはCtrl+C
```

**2. AAP GUIから実行**:
```
AAP UI > Templates > RHEL-Patch-Demo-Reset > Launch
Survey:
  - 実行モード: dry-run（確認のみ）または reset（実際にリセット）
```

**3. ansible-rulebookを手動再起動**（リセット後）:
```bash
# ansible-1サーバーで実行
# rulebookを再起動（コマンドは環境に応じて調整）
ansible-rulebook -i <inventory> --rulebook <rulebook.yml> ...
```

**Webhook送信に関する注意事項**:
- Satellite WebhookはContent View昇格時に自動送信されます
- ansible-rulebook停止中に昇格した場合、Webhookイベントは受信されません
- Satellite側でのWebhook再送機能はありません（イベント失効）
- リセット完了後、必ずansible-rulebookを再起動してください
- リセット時のWebhook（v3.0昇格）は、rulebook停止中のため意図的に受信しません

### リセット後の状態

```
Content View: RHEL7-Patch-Demo
└─ Version 3.0 (Pre-patch, RHSA-2023:7743除外)
    ├─ RHEL7_Dev
    └─ RHEL7_QA   ← node1 (curl 7.29.0-59.el7_9.1)

ホスト状態:
  node1 → RHEL7_QA/RHEL7-Patch-Demo
    - curl-7.29.0-59.el7_9.1.x86_64
    - libcurl-7.29.0-59.el7_9.1.x86_64
    - RHSA-2023:7743: Applicable but NOT Installable
  node2 → 変更なし（RHEL7_Prod/RHEL7-Patch-Demo）
```

**検証方法**:
```bash
# node1で確認
rpm -q curl libcurl
# → curl-7.29.0-59.el7_9.1.x86_64
# → libcurl-7.29.0-59.el7_9.1.x86_64

# RHSA確認
yum updateinfo list available | grep RHSA-2023:7743
# → 表示されない（Applicable but not Installable）
```

### トラブルシューティング

**リセット中にWorkflowが起動された**:
```
原因: ansible-rulebookが実行中だった
対処:
  1. 起動されたWorkflowを手動キャンセル
  2. ansible-rulebookを停止
  3. リセットを再実行
```

**RPMダウングレード失敗**:
```
原因: リポジトリに旧バージョンが存在しない
対処:
  1. Satellite UIでContent View v3.0の内容を確認
  2. QA環境にv3.0が昇格されているか確認
  3. yum clean metadata を実行
```

**RHSA状態が期待と異なる**:
```
原因: パッケージ情報の反映待ち
対処:
  1. 15秒の待機後に自動再試行（最大3分）
  2. 手動で insights-client を実行
  3. Satellite UIでホストのErrataを確認
```

### 安全性機能

**idempotent設計**:
- CV v3.0が既にQAにある場合は昇格スキップ
- RPMが既に旧バージョンの場合はダウングレードスキップ
- 再実行しても安全

**デフォルトdry-run**:
- Surveyのデフォルトは`dry-run`
- 実行計画のみ表示、変更なし

**対象ホスト制限**:
- Job Templateの`limit: "node1.example.com"`
- Playbook内のinventory_hostname確認
- node2への誤操作を防止

**環境保護**:
- Dev/Prod環境は変更なし
- v3.0の他環境への影響確認
- force昇格によるLifecycle順序への影響なし

