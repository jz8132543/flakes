#!/usr/bin/env bash
set -euo pipefail

# Migrate existing Komari credentials without rotating them, generate network
# quality keys, then encrypt everything with SOPS. Plaintext is kept only in a
# mode-0700 temporary directory and removed on exit.

output="${1:-secrets/komari-network-quality.yaml}"
force="${KOMARI_SECRETS_FORCE:-0}"

if [[ "$output" != secrets/*.yaml || "$output" == *".."* || "$output" == */ || "$output" == *$'\n'* ]]; then
        echo "output must be a repository-relative secrets/*.yaml path" >&2
        exit 2
fi
if [[ -e "$output" && "$force" != 1 ]]; then
        echo "refusing to overwrite $output; set KOMARI_SECRETS_FORCE=1 to replace it" >&2
        exit 2
fi
for command in openssl sops jq yq; do
        command -v "$command" >/dev/null || {
                echo "missing required command: $command" >&2
                exit 127
        }
done
if [[ ! -r .sops.yaml ]] || ! grep -q 'komari-network-quality' .sops.yaml; then
        echo "the generated .sops.yaml has no Komari rule; run 'nix develop' once, then rerun this script" >&2
        exit 2
fi
rule_found=0
age_recipient_count=0
in_key_group=0
current_age_count=0
while IFS= read -r line; do
        if [[ "$line" == "- key_groups:"* ]]; then
                in_key_group=1
                current_age_count=0
                continue
        fi
        if [[ "$line" == *'path_regex: secrets/komari-network-quality\.yaml$'* ]]; then
                rule_found=1
                age_recipient_count="$current_age_count"
                break
        fi
        if [[ "$line" == *"path_regex:"* ]]; then
                in_key_group=0
        fi
        if ((in_key_group)) && [[ "$line" =~ ^[[:space:]]+-[[:space:]]+age1[a-z0-9]+[[:space:]]*$ ]]; then
                ((current_age_count += 1))
        fi
done <.sops.yaml
if ((age_recipient_count < 3)); then
        echo "the active .sops.yaml has a stale Komari rule; run 'nix develop' before generating credentials" >&2
        exit 2
fi

umask 077
tmpdir="$(mktemp -d /tmp/komari-network-quality-secrets.XXXXXX)"
encrypted_tmp=""
cleanup() {
        rm -rf -- "$tmpdir"
        if [[ -n "$encrypted_tmp" ]]; then
                rm -f -- "$encrypted_tmp"
        fi
}
trap cleanup EXIT HUP INT TERM
mkdir -p -- "$(dirname -- "$output")"

if ! sops --decrypt --extract '["password"]' secrets/common.yaml >"$tmpdir/admin-password"; then
        echo "unable to migrate the existing Komari admin credential from secrets/common.yaml" >&2
        exit 1
fi
if ! sops --decrypt --extract '["komari"]["agent-auto-discovery-key"]' secrets/common.yaml >"$tmpdir/agent-auto-discovery-key"; then
        echo "unable to migrate the existing Komari discovery key from secrets/common.yaml" >&2
        exit 1
fi
if [[ ! -s "$tmpdir/admin-password" || ! -s "$tmpdir/agent-auto-discovery-key" ]]; then
        echo "existing Komari credentials are empty; refusing to generate a replacement" >&2
        exit 1
fi
openssl rand -hex 32 >"$tmpdir/gateway-auth"

openssl genpkey -algorithm ED25519 -out "$tmpdir/control-ca-key.pem" 2>/dev/null
openssl req -x509 -new -days 3650 -key "$tmpdir/control-ca-key.pem" \
        -out "$tmpdir/control-ca.pem" -subj "/CN=Komari Network Quality Control CA" \
        -addext "basicConstraints=critical,CA:TRUE,pathlen:1" \
        -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1

openssl genpkey -algorithm ED25519 -out "$tmpdir/task-ca-key.pem" 2>/dev/null
openssl req -x509 -new -days 3650 -key "$tmpdir/task-ca-key.pem" \
        -out "$tmpdir/task-ca.pem" -subj "/CN=Komari Network Quality Task CA" \
        -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
        -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1

openssl genpkey -algorithm ED25519 -out "$tmpdir/gateway-job-signing-key.pem" 2>/dev/null
openssl pkey -in "$tmpdir/gateway-job-signing-key.pem" -pubout -out "$tmpdir/gateway-public-key.pem" 2>/dev/null

make_probe() {
        local name="$1"
        local serial="$2"
        openssl genpkey -algorithm ED25519 -out "$tmpdir/$name-control-key.pem" 2>/dev/null
        openssl req -new -key "$tmpdir/$name-control-key.pem" \
                -out "$tmpdir/$name-control.csr" -subj "/CN=$name-probe" >/dev/null 2>&1
        openssl x509 -req -days 825 -in "$tmpdir/$name-control.csr" \
                -CA "$tmpdir/control-ca.pem" -CAkey "$tmpdir/control-ca-key.pem" \
                -set_serial "$serial" -out "$tmpdir/$name-control-cert.pem" \
                -extfile <(printf '%s\n' \
                        'basicConstraints=critical,CA:FALSE' \
                        'keyUsage=critical,digitalSignature' \
                        'extendedKeyUsage=clientAuth') >/dev/null 2>&1
        openssl genpkey -algorithm ED25519 -out "$tmpdir/$name-job-signing-key.pem" 2>/dev/null
}

make_probe fra0probe 1001
make_probe sjc2probe 1002

plain="$tmpdir/komari-network-quality.yaml"
jq -n \
        --rawfile admin "$tmpdir/admin-password" \
        --rawfile discovery "$tmpdir/agent-auto-discovery-key" \
        --rawfile gateway_auth "$tmpdir/gateway-auth" \
        --rawfile control_ca "$tmpdir/control-ca.pem" \
        --rawfile task_ca "$tmpdir/task-ca.pem" \
        --rawfile task_ca_key "$tmpdir/task-ca-key.pem" \
        --rawfile gateway_job_key "$tmpdir/gateway-job-signing-key.pem" \
        --rawfile gateway_public_key "$tmpdir/gateway-public-key.pem" \
        --rawfile fra0_cert "$tmpdir/fra0probe-control-cert.pem" \
        --rawfile fra0_key "$tmpdir/fra0probe-control-key.pem" \
        --rawfile fra0_job "$tmpdir/fra0probe-job-signing-key.pem" \
        --rawfile sjc2_cert "$tmpdir/sjc2probe-control-cert.pem" \
        --rawfile sjc2_key "$tmpdir/sjc2probe-control-key.pem" \
        --rawfile sjc2_job "$tmpdir/sjc2probe-job-signing-key.pem" \
        '{komari:{"admin-password":$admin,"agent-auto-discovery-key":$discovery,"network-quality":{
    "gateway-auth":$gateway_auth,"control-ca":$control_ca,"task-ca":$task_ca,"task-ca-key":$task_ca_key,
    "gateway-job-signing-key":$gateway_job_key,"gateway-public-key":$gateway_public_key,
    probes:{fra0probe:{"control-cert":$fra0_cert,"control-key":$fra0_key,"job-signing-key":$fra0_job},
      sjc2probe:{"control-cert":$sjc2_cert,"control-key":$sjc2_key,"job-signing-key":$sjc2_job}}}}}' |
        yq -P >"$plain"

encrypted_tmp="$(mktemp "$(dirname -- "$output")/.komari-network-quality.yaml.XXXXXX")"
if ! sops --encrypt --input-type yaml --output-type yaml \
        --filename-override "$output" --output "$encrypted_tmp" "$plain"; then
        echo "SOPS encryption failed; no secret file was written" >&2
        exit 1
fi
chmod 0600 "$encrypted_tmp"
mv -f -- "$encrypted_tmp" "$output"
encrypted_tmp=""
echo "Encrypted Komari credentials written to $output"
