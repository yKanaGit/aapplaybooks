# Satellite Content View Promotion API Verification

Satellite 6.18 REST APIを使用したContent View昇格の実装で使用するAPIエンドポイントと、実環境でのレスポンス構造確認用curlコマンドです。

## 前提条件

```bash
export SATELLITE_URL="https://satellite.example.com"
export SATELLITE_USERNAME="admin"
export SATELLITE_PASSWORD="your-password"
export SATELLITE_ORG_ID="1"  # OrganizationのID
```

## 1. Content View情報取得

Content View名からIDを取得します。

```bash
curl -k -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/katello/api/content_views?search=name%3D%22RHEL7-Patch-Demo%22&organization_id=${SATELLITE_ORG_ID}" \
  | python3 -m json.tool
```

**確認項目**:
- `results[0].id`: Content View ID
- `results[0].name`: Content View名（完全一致確認）
- `results[0].organization.id`: Organization ID

**期待される構造**:
```json
{
  "results": [
    {
      "id": 5,
      "name": "RHEL7-Patch-Demo",
      "organization": {
        "id": 1,
        "name": "Default Organization"
      }
    }
  ]
}
```

## 2. Content View Version情報取得

指定バージョンのContent View Version IDと昇格状態を取得します。

```bash
# Content View ID取得
CV_ID=$(curl -sk -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/katello/api/content_views?search=name%3D%22RHEL7-Patch-Demo%22&organization_id=${SATELLITE_ORG_ID}" \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['results'][0]['id'])")

# Content View Version取得
curl -k -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/katello/api/content_views/${CV_ID}/content_view_versions?version=4.0" \
  | python3 -m json.tool
```

**確認項目**:
- `results[0].id`: Content View Version ID
- `results[0].version`: バージョン番号（例: "4.0"）
- `results[0].environments`: 昇格済みLifecycle Environmentsの配列
- `results[0].environments[].id`: Environment ID
- `results[0].environments[].name`: Environment名

**期待される構造**:
```json
{
  "results": [
    {
      "id": 20,
      "version": "4.0",
      "content_view": {
        "id": 5,
        "name": "RHEL7-Patch-Demo"
      },
      "environments": [
        {
          "id": 1,
          "name": "Library"
        },
        {
          "id": 3,
          "name": "RHEL7_QA"
        }
      ]
    }
  ]
}
```

**昇格済み確認方法**:
`environments`配列に`"name": "RHEL7_QA"`が含まれていれば、既にQAに昇格済み。

## 3. Lifecycle Environment情報取得

Lifecycle Environment名からIDを取得します。

```bash
curl -k -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/katello/api/organizations/${SATELLITE_ORG_ID}/environments?search=name%3D%22RHEL7_QA%22" \
  | python3 -m json.tool
```

**確認項目**:
- `results[0].id`: Lifecycle Environment ID
- `results[0].name`: Environment名（完全一致確認）

**期待される構造**:
```json
{
  "results": [
    {
      "id": 3,
      "name": "RHEL7_QA",
      "organization": {
        "id": 1,
        "name": "Default Organization"
      }
    }
  ]
}
```

## 4. Content View Version昇格実行

```bash
# Content View Version ID取得
CVV_ID=$(curl -sk -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/katello/api/content_views/${CV_ID}/content_view_versions?version=4.0" \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['results'][0]['id'])")

# Lifecycle Environment ID取得
ENV_ID=$(curl -sk -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/katello/api/organizations/${SATELLITE_ORG_ID}/environments?search=name%3D%22RHEL7_QA%22" \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['results'][0]['id'])")

# 昇格実行
curl -k -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  -H "Content-Type: application/json" \
  -X POST \
  -d "{\"environment_ids\": [${ENV_ID}], \"force\": false}" \
  "${SATELLITE_URL}/katello/api/content_view_versions/${CVV_ID}/promote" \
  | python3 -m json.tool
```

**確認項目**:
- `id`: タスクID（Foreman Tasks APIで使用）
- `state`: タスク状態（例: "running", "planned"）

**期待される構造**:
```json
{
  "id": "a1b2c3d4-5678-90ab-cdef-1234567890ab",
  "label": "Actions::Katello::ContentView::Promote",
  "state": "planned",
  "result": "pending"
}
```

## 5. タスク完了確認

```bash
TASK_ID="a1b2c3d4-5678-90ab-cdef-1234567890ab"

curl -k -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/api/foreman_tasks/tasks/${TASK_ID}" \
  | python3 -m json.tool
```

**確認項目**:
- `state`: タスク状態
  - "planned": 計画済み
  - "running": 実行中
  - "paused": 一時停止
  - "stopped": 完了
- `result`: タスク結果（stateが"stopped"の場合のみ有効）
  - "success": 成功
  - "error": エラー
  - "warning": 警告

**期待される構造**:
```json
{
  "id": "a1b2c3d4-5678-90ab-cdef-1234567890ab",
  "label": "Actions::Katello::ContentView::Promote",
  "state": "stopped",
  "result": "success",
  "progress": 1.0,
  "humanized": {
    "action": "Promote",
    "output": "Content view version 4.0 promoted to RHEL7_QA"
  }
}
```

**タスク完了判定**:
- `state == "stopped"` かつ `result == "success"` で成功
- `state == "stopped"` かつ `result == "error"` で失敗

## 6. 昇格結果の再確認

昇格タスク成功後、実際にQAに昇格されたことを再確認します。

```bash
# Content View Version情報を再取得
curl -k -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/katello/api/content_views/${CV_ID}/content_view_versions?version=4.0" \
  | python3 -m json.tool

# environments配列に "name": "RHEL7_QA" が含まれることを確認
```

## 実装時の注意事項

1. **昇格済み確認**:
   - Content View Version取得時の`environments`配列に目的のEnvironment名が含まれているか確認
   - 含まれていれば昇格をスキップ

2. **タスクポーリング**:
   - タスク完了まで定期的にGET `/api/foreman_tasks/tasks/:id`を実行
   - タイムアウトを設定（例: 10分）
   - ポーリング間隔: 5秒

3. **エラーハンドリング**:
   - 各API呼び出しで404 Not Foundや403 Forbiddenを適切に処理
   - タスクが"error"で終了した場合、`humanized.errors`にエラー詳細が含まれる

4. **認証情報保護**:
   - 認証情報を含むタスクには`no_log: true`を設定
   - エラーメッセージにパスワードやトークンを含めない

## Playbookでの実装パターン

```yaml
- name: Get Content View information
  ansible.builtin.uri:
    url: "{{ satellite_url }}/katello/api/content_views?search=name=\"{{ content_view_name }}\"&organization_id={{ org_id }}"
    method: GET
    user: "{{ satellite_username }}"
    password: "{{ satellite_password }}"
    force_basic_auth: true
    validate_certs: false
    return_content: true
  register: cv_response
  delegate_to: localhost
  become: false
  no_log: true

- name: Check if already promoted to target environment
  ansible.builtin.set_fact:
    already_promoted: "{{ target_lifecycle_environment in (cvv_response.json.results[0].environments | map(attribute='name') | list) }}"
```
