# 顧客向けデモ操作ガイド

[セットアップ](SETUP-DEMO.md) のPhase 7まで完了した環境を使います。AAP GUIの **Templates** から指定したJob Templateを起動し、**Jobs** で結果を確認します。Slackはデモ用チャンネルを使います。

## デモ1　CVE差分検知とSlack通知

目的は、指定Content Viewに新しく現れたCVEを見つけ、重要度、影響ホスト、Satelliteから取得できたパッチ適用可否を添えてSlackに通知する流れを示すことです。

以下はすべて `RHEL-Vulnerability-Diff` のSurveyで操作します。各回で同じ **Content View**（`vulnerability_content_view`）を指定します。既定値は `RHEL7-Patch-Demo` です。**通知CVE件数**（`vulnerability_top`）の既定値は `10` です。

| 手順 | 実行モード `vulnerability_mode` | Slack通知実行 `vulnerability_send_slack` | 期待結果 |
| --- | --- | --- | --- |
| 1. ベースライン初期化 | `initialize` | `false` | 現在のCVE一覧をSatelliteに保存し、Job出力に `Baseline initialized` が表示されます。 |
| 2. 新規CVEをシミュレーション | `simulate` | `false` | **除外CVE（デモ用）**（`baseline_exclude_cves_text`）に、現在の対象Content Viewで検知済みのCVE IDを入力します。複数の場合はカンマ区切りです。指定CVEを除いたベースラインが保存されます。 |
| 3. 差分のdry-run | `detect` | `false` | **除外CVE（デモ用）**を空欄にします。指定CVEが新規差分として検知され、Slack payloadのプレビューがJob出力に表示されます。ベースラインは保持されます。 |
| 4. Slackへ実通知 | `detect` | `true` | 差分の通知をSlackで確認します。送信成功後、現在のCVE一覧でベースラインが更新されます。 |
| 5. 重複通知の確認 | `detect` | `true` | データに新しい差分がなければ `No new CVEs detected. Notification skipped.` と表示され、同じ差分は再通知されません。 |

シミュレーションに使うCVEはSatelliteのLightspeed画面で対象Content Viewの結果から選びます。AAPで候補を探す場合は補助の `RHEL-Vulnerability-Report` を使えます。その場合、起動時のExtra Variablesで `vulnerability_content_view` を同じ値に設定し、`vulnerability_send_slack: false` を維持します。CVEが現在の取得結果に存在しないと `simulate` は失敗します。Slack送信が失敗した場合はベースラインが更新されず、同じ差分を再試行できます。

通知件数の上限はSlackに載せる件数に適用されます。実送信が成功すると、現在取得したCVE全件がベースラインに記録されます。

## デモ2　EDAによるパッチ適用自動化

目的は、Satelliteの変更イベントをきっかけにパッチ適用、比較検証、通知までを自動で進めることです。

1. **昇格前の状態を確認します。** Satelliteで `RHEL7-Patch-Demo` のDevには対象RHSAを含む版、QAとProdには対象RHSAを含まない同じ版があることを確認します。node1はQA、node2はProdです。対象RHSAは初期状態でApplicable、InstallableはNoです。
2. **Bastionでルールブックを確認します。**

   ```bash
   cd ~/eda-demo
   ./manage-rulebook.sh check
   ```

   ポート5000の待ち受けが確認できることを見ます。停止していた場合は `./manage-rulebook.sh start` の後で再確認します。
3. **昇格をdry-runします。** AAPで `RHEL-Content-View-Promote` を起動し、Surveyの **実行モード**（`promote_mode`）を `dry-run` にします。Devの版、対象RHSA、昇格先の `RHEL7_QA`、昇格済みかどうかが出力されます。初期状態では `Already promoted: False` が期待値です。この操作は昇格を実行しません。
4. **実際に昇格します。** 同じJob Templateを `promote_mode=promote` で起動します。Satelliteで昇格タスクの成功とQAへの反映を確認します。既に昇格済みの場合は処理がスキップされます。新しいイベントを見せるにはデモリセット後に昇格します。
5. **Webhook受信とWorkflowを確認します。** Bastionで `./manage-rulebook.sh logs`、AAPの **Jobs** で `RHEL-Patch-EDA-Workflow` の自動起動を確認します。昇格Jobとは別の実行として表示されます。
6. **4段階の結果とSlack通知を確認します。** Workflowの各ノードとSlackメッセージを確認し、node1の `curl`／`libcurl` が更新され、node2は変更されていないことを示します。

| Workflowノード | Job Template | 確認点 |
| --- | --- | --- |
| Check | `RHEL-EDA-Patch-Check` | 両ホストの事前RPMを取得し、Content View、ライフサイクル環境、対象RHSAの適用可否を検証します。 |
| Apply | `RHEL-EDA-Patch-Apply` | node1の適用条件を再確認し、対象RHSAのパッチをnode1に適用します。 |
| Verify | `RHEL-EDA-Patch-Verify` | node1の更新後RPMを確認し、node2のRPMがCheck時点から変わっていないことを確認します。 |
| Notify | `RHEL-EDA-Patch-Notify` | 先行ノードの結果を検証し、共用のSlack Incoming Webhookに通知します。 |

## デモリセットと再実施

1. Bastionで `cd ~/eda-demo && ./manage-rulebook.sh stop` を実行し、`status` の `NOT RUNNING` を確認します。QAを旧版に戻す操作からパッチWorkflowが起動するのを防ぎます。
2. AAPで `RHEL-Patch-Demo-Reset` を起動し、Surveyの **実行モード**（`reset_mode`）を `dry-run` にします。現在のQA配置、戻し先となるProdの版、node1のRPM、必要な昇格・ダウングレードを確認します。
3. 同じJob Templateを `reset_mode=reset` で起動します。完了までルールブックを停止したままにします。
4. SatelliteでQAとProdが同じ旧版、Devが更新版のままであることを確認します。AAPのJob出力でnode1の `curl` と `libcurl` が旧版で、対象RHSAがApplicableかつInstallableではないことを確認します。必要に応じて両ホストで `rpm -q curl libcurl` を参照します。
5. Bastionで `./manage-rulebook.sh start` と `./manage-rulebook.sh check` を実行します。デモ2は再び昇格前の確認から実施できます。デモ1を繰り返す場合は `initialize` と `simulate` を使って別途差分を作り直します。

途中で止まった場合は [トラブルシューティング](TROUBLESHOOTING.md) のリセット再開手順を参照してください。
