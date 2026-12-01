# ファイル棚卸し

実装基準は `44ff515` です。追跡パス、スクリプト呼び出し・import、AAPのSCMとJob Template定義、Playbook、Rulebook、テスト、文書からの参照を照合しました。表のワイルドカードは追跡パスの集合を示します。資格情報ファイルと出力サンプルはパスと追跡状態のみ確認しています。

基準コミットの139ファイルと、今回追加した操作ガイド・棚卸しの計141ファイルを分類しました。現行の実行ファイルは20、依存ファイルは28、旧Slack承認方式は10、ELSは12、開発・テスト用は37、生成物・検証結果は5、現行文書は6、旧文書・開発経緯は23です。

## 現行デモで使用するファイル

| ファイル | 用途 |
| --- | --- |
| `setup-demo.sh`、`bootstrap-ssh.sh`、`setup-lightspeed-simple.sh`、`setup-patch-demo.sh` | 統合入口、MacからBastionへのSSH設定、LightspeedとInsights、Satelliteの初期コンテンツ構築。 |
| `restore-demo.sh`、`setup-vulnerability-report.py`、`setup-eda-patch-workflow.py`、`setup-content-view-promote.py`、`setup-patch-demo-reset.py` | Phase 4の実行順。復元だけが共通定義からAAP Projectを構築し、後続スクリプトが各リソースを用意。 |
| `setup-eda-rulebook.sh`、`setup-satellite-webhook.py`、`scripts/eda/manage-rulebook.sh` | Phase 5〜7で使用。Bastion上のOSS EDA構築・管理とSatellite Webhook構築・照合。 |
| `satellite-vulnerability-diff.yml`、`satellite-vulnerability-report.yml` | AAPのCVE差分・補助レポート。 |
| `rhel-content-view-promote.yml`、`rhel-eda-patch-*.yml`、`rhel-patch-demo-reset.yml` | AAPの昇格、Check／Apply／Verify／Notify、リセット。 |

## 現行デモの依存ファイル

| ファイル | 参照元・用途 |
| --- | --- |
| `requirements.txt`、`demo_config.py` | Phase 0のPython依存と共通設定モジュール。`demo_config.py` はPhase 4の復元実装がimportし、旧Slack Boltからも呼ばれます。 |
| `rhel-patch-demo-restore/restore_demo.py`、`rhel-patch-demo-restore/restore_aap.yml`、`rhel-patch-demo-restore/requirements.yml`、`rhel-patch-demo-restore/aap-config/demo-vars.yml`、`aap-config/current-settings.yml` | `restore-demo.sh` の本体、構文確認対象、Collection定義、RHDP既定値、Project・共通JobとWorkflowの定義。 |
| `rhel_patch.yml`、`slack_notify.yml`、`library/rhel_rpm_observation.py` | 旧方式と共有。`restore_demo.py` は前2本を構文確認し、GitHubの内容・Project同期と共通テンプレートを照合します。`rhel_patch.yml` はカスタムRPM観測モジュールを呼びます。 |
| `aap-resources/credential-types/*.yml`、`aap-resources/inventories/*.yml`、`aap-resources/job-templates/*.yml`、`aap-resources/workflows/*.yml` | 個別AAPリソース作成の宣言定義。Phase 7はJob TemplateとEDA Workflowの定義も読みます。 |
| `satellite_vulnerability.py`、`slack_notify.py` | CVE取得、Errataの補足、Slack payload生成・送信。デモ1の2本のPlaybookから呼ばれます。拡張子が異なる旧方式の `slack_notify.yml` とは用途が異なります。 |
| `eda-rulebooks/satellite-promote.yml`、`webhook-templates/katello-promote-json.erb` | RulebookとSatelliteのペイロード。デプロイ時にBastionに到達するIPやSatelliteのIDを解決します。 |
| `config/lightspeed.env.example`、`setup-vulnerability-report.sh` | 現行の個別手順で使える接続設定ひな型と、現行Pythonセットアップを呼ぶ互換ラッパー。統合入口は環境別の接続設定を自分で生成し、Pythonを直接呼びます。 |

参照の流れは `setup-demo.sh` → `restore-demo.sh` → AAP Project `RHEL-Patch-Demo`（GitHubの `main`）→ 各Job TemplateのPlaybookです。EDA側はSatellite Webhook → `satellite-promote.yml` → `RHEL-Patch-EDA-Workflow` → 4本のEDA Playbookです。`rhel_patch.yml` と `slack_notify.yml` は共通復元の検査対象なので、旧Slack用の入口と一緒に移すとPhase 4に影響します。

## 旧Slack承認方式のデモ

| ファイル | 関係 |
| --- | --- |
| `run-demo.sh`、`start-slack-demo.sh` | MacからSlack Boltの旧デモ実行・起動設定を行う入口。 |
| `slack-bolt/run_demo.py`、`slack-bolt/start_demo.py`、`slack-bolt/slack_app.py`、`slack-bolt/controller.py`、`slack-bolt/rhel_result.py`、`slack-bolt/requirements.txt` | 旧式の成果物監視、Slack承認、AAP操作、結果集約。`demo_config.py` と `aap-config/current-settings.yml` を一部共有します。 |
| `slack_approval_rulebook.yml`、`aap-config/demo.local.example.json` | 旧方式のSlack承認RulebookとMac側の設定ひな型。現行のBastion上のRulebookとは別の経路です。 |

## ELS関連の検証ファイル

| ファイル | 関係 |
| --- | --- |
| `rebuild-els-demo.sh`、`config/els-demo.env.example`、`scripts/els/*.sh` | RHEL 7 ELSの検証用入口とモジュール。ELSリポジトリ、IoP、Content View、VMaaS、ベースライン採取・検証をまとめます。統合Phaseからの呼び出しはありません。 |

## 開発・テスト用ファイル

| ファイル | 用途 |
| --- | --- |
| `tests/*.sh`、`tests/*.py`、`satellite-vulnerability/tests/*.py`、`rhel-patch-demo-restore/test_*.py`、`slack-bolt/test_*.py` | 統合モック、復元、Webhook、JSON、VMaaS、リセット、通知と旧Slack方式の回帰テスト。Hammer確認用のコマンド例も含みます。 |
| `test_parse_tags.py`、`test_setup_eda_data_formats.py`、`test_setup_satellite_webhook.py`、`test_ranking.yml`、`test.yml`、`connecttest.yml` | タグ、API形式、Webhook、ランキング、Playbookや接続の個別検証。ルート直下と `tests/` のWebhookテストは別ファイルです。 |
| `ao_demo_service.yml`、`collect_diagnostics.yml` | 別の `ao-rhel9-test` 検証ホスト向けのサービスと診断用Playbook。現行AAP Job Templateからの参照はありません。 |
| `setup-lightspeed.sh`、`scripts/lightspeed/*.sh` | モジュール分割された別のLightspeed再構築手順。Phase 2は `setup-lightspeed-simple.sh` を呼びます。 |
| `.gitignore`、`rhel-patch-demo-restore/.gitignore` | リポジトリと復元ディレクトリの除外設定。 |

## 一時生成物・検証結果

| 追跡ファイル | 参照状況と扱い |
| --- | --- |
| `output/slack_payload_satellite.json`、`output/test_single_cve.json` | 出力サンプルの候補。現行実行・テストからファイル名による参照は見つかりません。前者は [旧機能拡張報告](docs/SATELLITE_ENHANCEMENT_REPORT.md) から参照されています。`output/` は現在無視対象ですが、この2本は追跡済みです。 |
| `test_single_cve_report.json`、`test_top10_report.json` | ルートの検証出力候補。現行実行・テストからファイル名による参照は見つかりません。 |
| `tests/vmaas-sync-fixture.log` | VMaaSのログ見本の候補。現行のVMaaSテストはスクリプト内のログ例を使っており、このパスへの参照は見つかりません。 |

JSON／ログにはホスト名や過去の構成・応答が含まれる可能性があります。再配布や追跡解除を判断する前に所有者側で機密性と保管要否を確認します。

## 現行ドキュメント

| ファイル | 用途 |
| --- | --- |
| `README.md`、`ARCHITECTURE.md`、`SETUP-DEMO.md`、`DEMO-GUIDE.md`、`TROUBLESHOOTING.md`、`FILE-INVENTORY.md` | 現行の入口、構造、構築、GUI操作、切り分け、棚卸し。 |

## 旧ドキュメント・開発経緯

| ファイル | 関係 |
| --- | --- |
| `SETUP.md`、`CONFIGURATION.md`、`RESTORE.md`、`slack-bolt/README.md`、`del/**/*.md` | Mac常駐サービスやSlack承認方式の手順・設定。現行の共通復元と部品を共有する箇所があります。 |
| `README-satellite-vulnerability.md`、`docs/lightspeed-setup.md`、`docs/satellite-vulnerability.md`、`docs/AAP_INTEGRATION_GUIDE.md` | 旧手順と単体機能の参考資料。`docs/lightspeed-setup.md` は別入口 `setup-lightspeed.sh` の説明を含みます。 |
| `docs/els-demo-rebuild.md`、`docs/els-vulnerability-investigation.md` | ELSの再構築・検証の記録。 |
| `docs/satellite-api-verification.md`、`docs/satellite-content-view-api.md` | Satellite・Katello APIを照合した過去の記録。トラブルシューティングの根拠資料です。 |
| `docs/AAP_INTEGRATION_REPORT.md`、`docs/BUGFIX_REPORT.md`、`docs/DATE_FILTER_IMPLEMENTATION.md`、`docs/IMPLEMENTATION_REPORT.md`、`docs/INTEGRATION_SUMMARY.md`、`docs/MULTI_CVE_NOTIFICATION.md`、`docs/SATELLITE_ENHANCEMENT_REPORT.md`、`docs/SETUP_SCRIPT_IMPLEMENTATION.md` | 開発時点ごとの実装・修正・検証報告。現在の起動手順と検証状況は現行ドキュメントを参照します。 |

## 削除・移動候補

| 候補 | 理由と移動・削除前に確認する依存 |
| --- | --- |
| 旧Slack Boltの実行系と旧手順 | 現行のイベント経路から独立しています。将来まとめて保管する場合は、旧ラッパー、旧テスト、文書リンクを一緒に見直します。共通復元・AAP Projectが参照するPlaybook、設定、モジュールは現行依存として残します。 |
| ELSの入口・モジュール・手順 | 現行Phaseから独立した検証系です。保管先を変更する場合は `rebuild-els-demo.sh` の相対パスとELS手順のリンクを見直します。 |
| 別方式のLightspeed構築と関連資料 | 標準入口は簡易スクリプトです。旧入口と `scripts/lightspeed/` は互いに依存し、旧手順に参照があります。個別の互換利用が残っているか確認してから扱います。 |
| 開発報告書と `del/` の旧文書 | 履歴としてまとめる候補です。API検証資料への現行リンクと、報告書同士のリンクを保ちます。 |
| 上表の追跡済みJSONおよびログ見本 | 実行依存が見つからなかった追跡解除候補です。報告書から参照される例と検証証跡の保管要否を確認します。機密性が確認された場合は追跡解除に加え、資格情報の失効やGit履歴への対応を別途判断します。 |

## Git管理の確認

- `.demo-local/`、仮想環境、`lightspeed.env`、`lightspeed.env.backup.*`、`els-demo.env`、`.credentials.env`、`.eda-credentials*.env`、`eda.env`、鍵・トークンの主な拡張子は除外対象です。環境別の `credentials.env` は `.demo-local/` の配下です。
- `git ls-files -ci --exclude-standard` が示す、現在の除外規則と重なる追跡済みファイルは `output/slack_payload_satellite.json` と `output/test_single_cve.json` です。ルートの検証JSON2本とログ見本1本も引き続き追跡されています。
- 現在のバックアップ規則は `lightspeed.env.backup.*` の命名に対応しています。`lightspeed.env.bak`、`els-demo.env.backup`、`eda.env.backup`、`.credentials.env.bak` のような別名は対策候補です。バックアップを作る場合は既存の除外対象 `.demo-local/` 配下に置けます。
- ローカルの `lightspeed.env.backup.20261201-114145` は除外規則の対象です。`.claude/settings.local.json` は未追跡のローカル設定です。どちらもパスの状態のみ確認しました。
- 機密情報の確認対象は、上表の生成JSON・ログ、未追跡の環境設定・バックアップ・実行ログです。共有やコミットの前に管理者が必要な範囲で精査します。追跡パスの確認は資格情報の有無を保証する検査とは別です。
