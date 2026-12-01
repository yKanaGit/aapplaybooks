# 現行RHDPデモのアーキテクチャ

`RHEL-Patch-Demo` はAAP ControllerのGit Projectです。ControllerはGitHubの `main` から定義されたPlaybookを同期し、各Job Templateを実行環境（Execution Environment）で実行します。RHDPの `ansible-1` はMacからのSSHの踏み台であり、この構成ではAAPの接続先とOSS `ansible-rulebook` の実行ホストも兼ねます。

```mermaid
flowchart LR
    mac["Mac<br/>setup-demo.sh / AAP GUI"] -->|SSH| bastion
    mac -->|HTTPS| aap
    mac -->|HTTPS Satellite API| sat
    git["GitHub<br/>main"] -->|Git over HTTPS| aap

    subgraph rhdp["RHDP"]
        subgraph ansible1["ansible-1"]
            bastion["Bastion SSH"]
            aap["AAP Controller<br/>RHEL-Patch-Demo Project"]
            eda["OSS ansible-rulebook<br/>ansible.eda.webhook"]
        end
        sat["Satellite<br/>Lightspeed / Content View / Webhook"]
        n1["node1<br/>QA / パッチ対象"]
        n2["node2<br/>Prod / 比較対象"]
        n3["node3<br/>Insights Client導入"]
    end

    bastion -->|SSH| sat
    bastion -->|SSH| n1
    bastion -->|SSH| n2
    bastion -->|SSH| n3
    aap -->|HTTPS API / SSH| sat
    sat -->|HTTP POST / Bearer| eda
    eda -->|HTTPS / OAuth| aap
    aap -->|SSH| n1
    aap -->|SSH| n2
    n1 -->|Insights / レポジトリ| sat
    n2 -->|Insights / レポジトリ| sat
    aap -->|HTTPS POST| slack["Slack Incoming Webhook"]
```

Git ProjectはAAPからGitHubを取得します。Macの復元処理もGitHub APIで共通PlaybookのSCM上の内容を照合します。

| コンポーネント | 役割 |
| --- | --- |
| Lightspeed on Satellite | Insights Clientを登録したホストの情報と同期済みのCVEデータから脆弱性を評価します。デモ1はLightspeed APIからCVE・影響ホストを取得し、SatelliteのErrata APIも参照します。 |
| Satellite Content View | ソース `RHEL7` からデモ用 `RHEL7-Patch-Demo` を構成します。初期状態では `RHEL7_Dev` の版に対象RHSAが含まれ、`RHEL7_QA` と `RHEL7_Prod` は対象RHSAを除いた同じ版を使います。実行時にはライフサイクル環境から版を特定します。 |
| node1 / node2 / node3 | `node1.example.com` はQAのパッチ適用・リセット対象です。`node2.example.com` はProdの比較対照で、CheckとVerifyで観測します。node1とnode2はInsights Clientを登録します。node3はクライアントをインストールするだけで、登録とパッチWorkflowの対象外です。 |
| AAP Controller | Project、Inventory、Credential、各Job Template、Workflowを管理します。Satellite APIの資格情報とSlack URLはAAP CredentialからPlaybookへ渡されます。SatelliteへのSSHはWorkshop Credentialを使います。 |
| Satellite Webhook | 昇格成功イベントをテンプレート `Katello Promote JSON` でJSON化し、Bastionの内部アドレスへ `POST /endpoint`（TCP 5000）で送ります。送信先アドレスはBastionからSatelliteへの経路に基づき検出します。 |
| OSS ansible-rulebook | イベントをBearer認証し、組織、Content View、QAへの昇格、タスク成功を確認します。Prod、Dev、Libraryを含むイベントはルール条件を満たしません。該当時はAAP OAuth Tokenで `RHEL-Patch-EDA-Workflow` を `apply_patch=true` で起動します。 |
| Slack Incoming Webhook | CVE差分とパッチ結果の通知先です。どちらもAAPの `Slack Incoming Webhook` Credentialから同じURLを使用します。 |

## デモ1のデータフロー

```mermaid
sequenceDiagram
    actor U as デモ担当者
    participant A as AAP / RHEL-Vulnerability-Diff
    participant S as Satellite / Lightspeed
    participant W as Slack Incoming Webhook

    U->>A: initialize または simulate
    A->>S: HTTPSで対象Content ViewのCVEを取得
    A->>S: SSHでベースラインを保存
    U->>A: detect
    A->>S: HTTPSで最新CVEと参照可能なErrata状態を取得
    A->>S: SSHでベースラインを取得
    A->>A: CVE差分を重要度とCVSSで順位付け
    alt 新規CVEあり、Slack送信あり
        A->>W: HTTPSで通知
        W-->>A: 成功応答
        A->>S: SSHでベースラインを更新
    else 新規CVEあり、Slack送信なし
        A-->>U: Job出力に通知プレビュー
    else 新規CVEなし
        A-->>U: 通知スキップ
    end
```

ベースラインはSatelliteの `/var/lib/rhel-patch-demo/baseline/` にあり、Satellite URL、組織ID、Content View名で識別します。`simulate` は現在のCVE一覧から指定CVEを除外したベースラインを保存します。

## デモ2とリセットのデータフロー

```mermaid
sequenceDiagram
    actor U as デモ担当者
    participant A as AAP Controller
    participant S as Satellite
    participant E as ansible-rulebook
    participant R as node1 / node2
    participant W as Slack Incoming Webhook

    U->>A: RHEL-Content-View-Promote / promote
    A->>S: Devの版をQAへ昇格
    S->>E: 昇格成功Webhook
    E->>A: RHEL-Patch-EDA-Workflowを起動
    A->>S: Check / ApplyでErrataを確認
    A->>R: Checkで両ホストのRPMを取得
    A->>R: Applyでnode1に対象パッチを適用
    A->>R: Verifyでnode1の更新とnode2の未変更を確認
    A->>W: Notifyで確認結果を送信
    U->>E: ルールブックを停止
    U->>A: RHEL-Patch-Demo-Reset / reset
    A->>S: Prodの版を特定し、必要ならQAへ戻す
    A->>R: 必要ならnode1のcurlとlibcurlをダウングレード
    A->>S: QA配置、DevとProdの維持、Errataを確認
    U->>E: ルールブックを起動
```

QAを旧版へ戻す昇格もイベントを発生させ得るため、リセット前にはルールブックを停止します。パッチのリセットと、デモ1のベースライン初期化は別のAAP Job Templateで行います。 [デモ操作手順](DEMO-GUIDE.md)
