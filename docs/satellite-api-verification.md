# Satellite API Response Verification

EDA Patch Workflow実装で使用するSatellite REST APIのレスポンス構造を確認するためのcurlコマンドです。

## 前提条件

```bash
export SATELLITE_URL="https://satellite.example.com"
export SATELLITE_USERNAME="admin"
export SATELLITE_PASSWORD="your-password"
```

## Host情報取得

```bash
# node1のHost情報取得
curl -k -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/api/v2/hosts?search=name%20%3D%20node1.example.com" \
  | python3 -m json.tool

# 確認項目:
# - results[0].id: Host ID
# - results[0].name: ホスト名（完全一致確認）
# - Content View取得パス（要確認）
# - Lifecycle Environment取得パス（要確認）
```

**期待される構造**（要検証）:
```json
{
  "results": [
    {
      "id": 8,
      "name": "node1.example.com",
      "content_facet_attributes": {
        "content_view": {
          "name": "RHEL7-Patch-Demo"
        },
        "lifecycle_environment": {
          "name": "RHEL7_QA"
        }
      }
    }
  ]
}
```

## Errata情報取得

```bash
# node1のRHSA-2023:7743情報取得
# まずHost ID取得
HOST_ID=$(curl -k -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/api/v2/hosts?search=name%20%3D%20node1.example.com" \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['results'][0]['id'])")

# Errata情報取得
curl -k -u "${SATELLITE_USERNAME}:${SATELLITE_PASSWORD}" \
  "${SATELLITE_URL}/api/v2/hosts/${HOST_ID}/errata?include_applicable=true&search=errata_id%20%3D%20RHSA-2023:7743" \
  | python3 -m json.tool

# 確認項目:
# - results[0].errata_id: RHSA ID（完全一致確認）
# - results[0].installable: true/false
```

**期待される構造**（要検証）:
```json
{
  "results": [
    {
      "errata_id": "RHSA-2023:7743",
      "installable": true,
      "applicable": true
    }
  ]
}
```

## 実環境での検証手順

1. 上記curlコマンドを実環境で実行
2. 実際のJSONレスポンス構造を確認
3. Content View/Lifecycle Environmentの取得パスを特定
4. Playbookのjsonパス式を実際の構造に合わせて修正

## 既知の問題

現在の実装では以下のパスを使用していますが、**未検証**です：

```yaml
_satellite_content_view: "{{ satellite_host_response.json.results[0].content_facet_attributes.content_view.name }}"
_satellite_lifecycle_env: "{{ satellite_host_response.json.results[0].content_facet_attributes.lifecycle_environment.name }}"
```

実環境で上記curlコマンドを実行し、正確なJSONパスを特定してください。
