#!/usr/bin/env bash
# Smoke test of the ResourceRequest Status Policy on the live dev cluster with REAL Keycloak tokens
# (client "smoke", password grant, created in Keycloak for the run and removed again; the realm file and a running Keycloak stay untouched). Proves what envtest cannot: the OIDC username and groups claim
# reach request.userInfo (ADR 0002: empty prefixes) and the policy decides on them.
# Usage: smoke-policy.sh <admin-kubeconfig> <context> <keycloak-url> <ca-file>
set -euo pipefail
KCFG=$1 CTX=$2 KC=$3 CA=$4
NS=portal
HERE=$(cd "$(dirname "$0")" && pwd)
FIX=$HERE/../fixtures/requests/rr-pending.yaml
admin() { kubectl --kubeconfig "$KCFG" --context "$CTX" "$@"; }
TMP=$(mktemp -d)
SMOKE_ID="" ATOK=""
cleanup() {
  admin -n $NS delete resourcerequest -l smoke=policy --ignore-not-found >/dev/null 2>&1 || true
  [[ -n $SMOKE_ID ]] && curl -s --cacert "$CA" -X DELETE -H "Authorization: Bearer $ATOK" "$KC/admin/realms/portal/clients/$SMOKE_ID" >/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

# Create client "smoke" (a copy of "claimant" with password grant) through the admin API unless it exists.
kc() { curl -fs --cacert "$CA" -H "Authorization: Bearer $ATOK" "$@"; }
ATOK=$(curl -fs --cacert "$CA" -d grant_type=password -d client_id=admin-cli -d username=admin -d password=admin \
  "$KC/realms/master/protocol/openid-connect/token" | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])') \
  || { echo "FAIL: cannot log in to the Keycloak admin API (make oidc-up)"; exit 1; }
if [[ $(kc "$KC/admin/realms/portal/clients?clientId=smoke") == "[]" ]]; then
  kc "$KC/admin/realms/portal/clients?clientId=claimant" | python3 -c '
import sys, json
c = json.load(sys.stdin)[0]
for k in ("id", "redirectUris", "webOrigins", "attributes", "baseUrl", "rootUrl"): c.pop(k, None)
for m in c.get("protocolMappers", []): m.pop("id", None)
c.update(clientId="smoke", name="Smoke tests (password grant, created by make smoke-policy)", standardFlowEnabled=False, directAccessGrantsEnabled=True)
print(json.dumps(c))' > "$TMP/smoke-client.json"
  kc -X POST -H 'Content-Type: application/json' -d @"$TMP/smoke-client.json" "$KC/admin/realms/portal/clients"
  SMOKE_ID=$(kc "$KC/admin/realms/portal/clients?clientId=smoke" | python3 -c 'import sys,json;print(json.load(sys.stdin)[0]["id"])')
fi

# Users authenticate with ONLY the bearer token: an empty kubeconfig, so the admin cert cannot leak in.
SERVER=$(admin config view --raw --minify -o jsonpath='{.clusters[0].cluster.server}')
admin config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > "$TMP/k8s-ca.crt"
: > "$TMP/empty"
token() { curl -fs --cacert "$CA" -d grant_type=password -d client_id=smoke -d "username=$1" -d password=dev-password \
  "$KC/realms/portal/protocol/openid-connect/token" | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])'; }
as() { local v=TOK_$1; shift; kubectl --kubeconfig "$TMP/empty" --server "$SERVER" --certificate-authority "$TMP/k8s-ca.crt" --token "${!v}" "$@"; }
for u in alice bob carol; do
  t=$(token $u) || { echo "FAIL: no token for $u (Keycloak up? make oidc-up)"; exit 1; }
  printf -v "TOK_$u" %s "$t"
done

fails=0
ok()   { echo "  ok   $1"; }
bad()  { echo "  FAIL $1"; fails=$((fails+1)); }
expect_ok()     { local what=$1; shift; if "$@" >/dev/null 2>"$TMP/err"; then ok "$what"; else bad "$what: $(cat "$TMP/err")"; fi; }
expect_denied() { local what=$1 pat=$2; shift 2; if "$@" >/dev/null 2>"$TMP/err"; then bad "$what: accepted"; elif grep -q "$pat" "$TMP/err"; then ok "$what"; else bad "$what: denied for another reason: $(cat "$TMP/err")"; fi; }

echo "identity as the API server sees it"
who() { as "$1" auth whoami -o jsonpath='{.status.userInfo.username} {.status.userInfo.groups}'; }
[[ $(who bob) == "bob "*approvers-a* ]] && ok "bob: username 'bob', group approvers-a, no prefix" || bad "bob identity: $(who bob)"
[[ $(who carol) == "carol "*approvers-b* ]] && ok "carol: username 'carol', group approvers-b" || bad "carol identity: $(who carol)"

new_request() { # name creator requester
  awk -v n="$1" -v r="$3" '/^status:/{exit} /^  name: rr-pending$/{print "  name: " n; next} /^  namespace: portal$/{print; print "  labels: {smoke: policy}"; next} /^  requester: /{print "  requester: " r; next} {print}' "$FIX" \
    | as "$2" -n $NS create -f - >/dev/null
  admin --as=system:serviceaccount:portal-system:controller -n $NS patch resourcerequest "$1" --subresource=status --type=merge \
    -p '{"status":{"phase":"pending","approvalStages":[{"name":"stage-a","state":"active"},{"name":"stage-b","state":"pending"}]}}' >/dev/null
}
decide() { # name user approver [prior-approver]: the patch replaces the decisions array, so a prior decision must be resent. Raw PATCH like the gateway: approvers hold no read verbs, kubectl patch would GET first.
  local v=TOK_$2 code prior=""
  [[ -n ${4:-} ]] && prior="{\"approver\":\"$4\",\"action\":\"approve\",\"timestamp\":\"2026-12-08T10:00:00Z\"},"
  code=$(curl -s --cacert "$TMP/k8s-ca.crt" -o "$TMP/body" -w '%{http_code}' -X PATCH -H "Authorization: Bearer ${!v}" \
    -H 'Content-Type: application/merge-patch+json' \
    "$SERVER/apis/portal.example.com/v1/namespaces/$NS/resourcerequests/$1/status" \
    -d "{\"status\":{\"approvalStages\":[{\"name\":\"stage-a\",\"state\":\"active\",\"decisions\":[${prior}{\"approver\":\"$3\",\"action\":\"approve\",\"timestamp\":\"2026-12-08T10:00:00Z\"}]},{\"name\":\"stage-b\",\"state\":\"pending\"}]}}")
  [[ $code == 2* ]] && return 0
  cat "$TMP/body" >&2; return 1
}

R=rr-smoke-$$
new_request "$R" alice alice
echo "policy decisions"
expect_denied "bob forges approver 'carol'"            "must be the authenticated user" decide "$R" bob carol
expect_denied "carol (group approvers-b) on stage-a"   "not eligible for this stage"            decide "$R" carol carol
expect_ok     "bob (group approvers-a) approves as himself" decide "$R" bob bob
expect_denied "bob decides a second time"              "decides a stage once"      decide "$R" bob bob bob

R2=rr-smoke-self-$$
new_request "$R2" bob bob
expect_denied "bob approves his own request"           "cannot decide their own request"            decide "$R2" bob bob

[[ $fails -eq 0 ]] && echo "smoke: all passed" || { echo "smoke: $fails failed"; exit 1; }
