#!/usr/bin/env bash
# 將公版 Loon.conf 與私人插件清單合併，產出自用版 Loon_personal.conf
# 用法：bash Loon_personal.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BASE_CONF="$SCRIPT_DIR/Loon.conf"
PERSONAL_DIR="$SCRIPT_DIR/loon_personal"
ENV_FILE="$PERSONAL_DIR/env.sh"
PLUGINS_FILE="$PERSONAL_DIR/plugins.list"
MITM_FILE="$PERSONAL_DIR/mitm.conf"
OUTPUT_CONF="$PERSONAL_DIR/Loon_personal.conf"

if [[ ! -f "$BASE_CONF" ]]; then
  echo "❌ 找不到公版配置：$BASE_CONF" >&2
  exit 1
fi

if [[ ! -f "$PLUGINS_FILE" ]]; then
  echo "❌ 找不到私人插件清單：$PLUGINS_FILE" >&2
  exit 1
fi

# 載入個人變數（若有設定）
APP_NAME=""
NODELIST_LINK=""
SUBS_DOMAIN=""
ICLOUD_OUTPUT=""
GIST_ID=""

if [[ -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  source "$ENV_FILE"
fi

TMP_CONF="$(mktemp)"
trap 'rm -f "$TMP_CONF"' EXIT

# 若 SUBS_DOMAIN 留空且有填 NODELIST_LINK，自動從 NODELIST_LINK 擷取域名
if [[ -z "$SUBS_DOMAIN" && -n "$NODELIST_LINK" ]]; then
  SUBS_DOMAIN="$(printf '%s' "$NODELIST_LINK" | sed -E 's#^[a-zA-Z]+://##; s#/.*$##; s#\?.*$##; s#:[0-9]+$##')"
fi

# 1. 複製公版並替換面板佔位符（若有填寫 env.sh）
cp "$BASE_CONF" "$TMP_CONF"

awk \
  -v app_name="$APP_NAME" \
  -v nodelist_link="$NODELIST_LINK" \
  -v subs_domain="$SUBS_DOMAIN" \
  '
  function replace_all(str, find, repl,    pos, out, flen) {
    if (repl == "") return str
    flen = length(find)
    out = ""
    while ((pos = index(str, find)) > 0) {
      out = out substr(str, 1, pos - 1) repl
      str = substr(str, pos + flen)
    }
    return out str
  }
  {
    line = $0
    line = replace_all(line, "$app_name", app_name)
    line = replace_all(line, "$nodelist_link", nodelist_link)
    if (subs_domain != "" && index(line, "$subs_domain") > 0) {
      n = split(subs_domain, domains, ",")
      for (i = 1; i <= n; i++) {
        d = domains[i]
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", d)
        if (d != "") {
          print replace_all(line, "$subs_domain", d)
        }
      }
      next
    }
    print line
  }' "$TMP_CONF" > "${TMP_CONF}.sub"
mv "${TMP_CONF}.sub" "$TMP_CONF"

# 2. 注入私人插件清單至 [Plugin] 區塊末尾（依 URL 自動去重）
awk -v plugins_file="$PLUGINS_FILE" '
  function extract_url(s,    arr) {
    sub(/^[[:space:]]+/, "", s)
    if (s == "" || substr(s, 1, 1) == "#") return ""
    split(s, arr, ",")
    gsub(/[[:space:]]+$/, "", arr[1])
    return arr[1]
  }
  BEGIN {
    in_plugin = 0
    injected = 0
  }
  /^\[.*\]/ {
    if (in_plugin && !injected) {
      inject_plugins()
      injected = 1
    }
    in_plugin = ($0 ~ /^\[Plugin\][[:space:]]*$/)
  }
  {
    if (in_plugin) {
      u = extract_url($0)
      if (u != "") seen[u] = 1
    }
    print $0
  }
  END {
    if (!injected) {
      if (!in_plugin) {
        print ""
        print "[Plugin]"
      }
      inject_plugins()
    }
  }
  function inject_plugins(    line, u, added) {
    added = 0
    while ((getline line < plugins_file) > 0) {
      sub(/\r$/, "", line)
      if (line ~ /^[[:space:]]*\[Plugin\][[:space:]]*$/) {
        continue
      }
      u = extract_url(line)
      if (u != "" && (u in seen)) {
        continue
      }
      if (!added) {
        print ""
        print "# --- 以下為自動注入之私人插件 ---"
        added = 1
      }
      if (u != "") seen[u] = 1
      print line
    }
    close(plugins_file)
  }
' "$TMP_CONF" > "$OUTPUT_CONF"

# 2.5 選配：注入私人 [MITM] 設定（含 ca-p12 / ca-passphrase / enable），避免全覆蓋更新洗掉 MitM 證書
if [[ -f "$MITM_FILE" ]] && grep -qE '^[[:space:]]*[^#[:space:]]' "$MITM_FILE"; then
  awk -v mitm_file="$MITM_FILE" '
    BEGIN {
      in_mitm = 0
      injected = 0
    }
    /^\[.*\]/ {
      if (in_mitm && !injected) {
        inject_mitm()
        injected = 1
      }
      in_mitm = ($0 ~ /^\[[Mm][Ii][Tt][Mm]\][[:space:]]*$/)
    }
    {
      print $0
    }
    END {
      if (!injected) {
        if (!in_mitm) {
          print ""
          print "[MITM]"
        }
        inject_mitm()
      }
    }
    function inject_mitm(    line) {
      while ((getline line < mitm_file) > 0) {
        sub(/\r$/, "", line)
        if (line ~ /^[[:space:]]*\[[Mm][Ii][Tt][Mm]\][[:space:]]*$/) {
          continue
        }
        print line
      }
      close(mitm_file)
    }
  ' "$OUTPUT_CONF" > "${TMP_CONF}.mitm"
  mv "${TMP_CONF}.mitm" "$OUTPUT_CONF"
fi

echo "✅ 已產出自用配置：$OUTPUT_CONF"

# 檢查是否仍有未替換的面板佔位符
if grep -qE '\$(app_name|nodelist_link|subs_domain)' "$OUTPUT_CONF"; then
  echo "⚠️  提醒：輸出檔仍含 \$app_name / \$nodelist_link / \$subs_domain，請填寫 $ENV_FILE 後重跑。"
fi

# 3. 選配：同步至 iCloud Drive
if [[ -n "$ICLOUD_OUTPUT" ]]; then
  mkdir -p "$(dirname "$ICLOUD_OUTPUT")"
  cp "$OUTPUT_CONF" "$ICLOUD_OUTPUT"
  echo "☁️  已同步至 iCloud Drive：$ICLOUD_OUTPUT"
fi

# 4. 選配：推送至 GitHub Secret Gist（需先安裝並登入 gh CLI）
if [[ -n "$GIST_ID" ]]; then
  if command -v gh >/dev/null 2>&1; then
    gh gist edit "$GIST_ID" -a "$OUTPUT_CONF" >/dev/null
    echo "🚀 已更新 Secret Gist：$GIST_ID"
    GH_USER="$(gh api user --jq .login 2>/dev/null || true)"
    if [[ -n "$GH_USER" ]]; then
      echo "🔗 固定 Raw 網址：https://gist.githubusercontent.com/${GH_USER}/${GIST_ID}/raw/$(basename "$OUTPUT_CONF")"
    else
      echo "🔗 固定 Raw 網址：https://gist.githubusercontent.com/<你的帳號>/${GIST_ID}/raw/$(basename "$OUTPUT_CONF")"
    fi
  else
    echo "⚠️  未安裝 GitHub CLI (gh)，略過 Gist 推送。" >&2
  fi
fi
