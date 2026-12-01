# RHDPでのCVE差分通知とパッチ適用デモ

Red Hat Demo Platform（RHDP）上で、脆弱性の検知からパッチ適用と結果通知までをデモするリポジトリです。Macから `setup-demo.sh` で環境を準備し、デモ担当者はAnsible Automation Platform（AAP）のGUIから操作します。

| デモ | 見せること |
| --- | --- |
| 1. CVE差分検知とSlack通知 | Lightspeed on Satelliteから取得したCVEをベースラインと比較し、新規CVE、重要度、影響ホスト、取得できたパッチ適用可否をSlackに通知します。 |
| 2. EDAによるパッチ適用 | SatelliteでContent ViewをQAへ昇格すると、Webhookを受けたOSS `ansible-rulebook` がAAP Workflowを起動します。Workflowはnode1のパッチを適用し、node2が変わっていないことも確認してSlackに通知します。 |

Red Hat Satellite、Lightspeed on Satellite、Red Hat Enterprise Linux（RHEL）、Red Hat Ansible Automation PlatformのControllerを使用します。BastionではOSSの `ansible-rulebook` と `ansible.eda` collectionが稼働します。デモ1はAAPからSatelliteのCVE・Errata情報を参照し、デモ2はSatelliteからBastionへのイベントで始まります。両デモは同じSlack Incoming Webhookを使用します。通信経路と各ホストの役割は [ARCHITECTURE.md](ARCHITECTURE.md) を参照してください。

## 新規RHDP環境から始める

1. RHDP環境を払い出し、AAP GUIで `Write` スコープのOAuth Tokenを発行します。
2. Macにリポジトリを取得し、次を実行します。RHDPドメインと認証情報は開始時に入力します。

   ```bash
   git clone https://github.com/yKanaGit/aapplaybooks.git
   cd aapplaybooks
   ./setup-demo.sh
   ```

3. Phase 7まで完了したら、AAP GUIでデモ1のベースラインを初期化します。顧客向け操作とリセットの手順は [DEMO-GUIDE.md](DEMO-GUIDE.md) にあります。

## ドキュメント

| ドキュメント | 内容 |
| --- | --- |
| [SETUP-DEMO.md](SETUP-DEMO.md) | 前提条件、トークン発行、統合構築、再開、個別スクリプトでの切り分け |
| [DEMO-GUIDE.md](DEMO-GUIDE.md) | AAP GUIでの両デモとリセット |
| [ARCHITECTURE.md](ARCHITECTURE.md) | コンポーネント、通信経路、作業の流れ |
| [TROUBLESHOOTING.md](TROUBLESHOOTING.md) | 観測済みの問題、原因候補、確認と復旧 |
| [FILE-INVENTORY.md](FILE-INVENTORY.md) | 追跡ファイルの分類、実行依存、旧手順・開発報告への索引、Git管理の棚卸し |

## 検証状況

- **実RHDPで確認済み**。個別スクリプトでの新規環境構築、両デモの動作、リセットの回帰。
- **ローカルで確認済み**。実装コミット `44ff515` の統合モック15件、Webhook検証1件、AAP復元・検証30件、リセット9件、JSON検証36件、VMaaS同期検証18件。
- **未検証**。新規RHDPでの `setup-demo.sh` の通し実行。既存のHTTP統合テストは、ローカルサンドボックスのループバック制限で未検証です。
- **既知のテスト差分**。既存Slack表示テストの3アサーションで、RHSAの未取得時の表示と、ホストのContent View／Lifecycle Environmentの入力形式に差があります。
