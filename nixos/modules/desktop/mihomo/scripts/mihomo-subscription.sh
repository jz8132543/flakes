# shellcheck shell=bash
set -euo pipefail
umask 077

# Only the subscription is managed here. Leave geodata to Nix and the kernel.

download() {
        local url="$1" output="$2"
        # curl reads the URL on stdin so the token never appears in process arguments.
        printf 'url = "%s"\n' "$url" | curl -q --config - \
                --fail --silent --location --noproxy '*' \
                --proto '=https' --proto-redir '=https' \
                --connect-timeout 15 --max-time 60 --max-filesize 10485760 \
                --output "$output"
}

validate_config() {
        local config="$1"
        "${MIHOMO_BIN:?}" -t -d "${MIHOMO_DATA_DIR:?}" -f "$config" >/dev/null 2>&1
}

fetch_subscription() {
        local url fallback_url temporary
        url="$(<"$CREDENTIALS_DIRECTORY/url")"
        if [[ ! $url =~ ^https://[^[:space:]\"\\]+$ ]]; then
                echo "Invalid Mihomo subscription URL" >&2
                return 1
        fi

        temporary="$(mktemp "$RUNTIME_DIRECTORY/.subscription.XXXXXX")"
        if ! download "$url" "$temporary" 2>/dev/null; then
                if [[ $url == */aster.yaml ]]; then
                        fallback_url="${url%aster.yaml}mihomo.yaml"
                        if download "$fallback_url" "$temporary" 2>/dev/null; then
                                # During migration the dedicated Aster path may
                                # not be published yet. Convert only this legacy
                                # fallback and keep the proxy listeners private.
                                if ! yq -i '
                                        ."allow-lan" = false |
                                        ."bind-address" = "127.0.0.1" |
                                        .proxies |= map(
                                                if .type == "hysteria2" then
                                                        del(.sni) |
                                                        .type = "tsubasa" |
                                                        .paths = 1 |
                                                        .mtu = 1452 |
                                                        .fec = true |
                                                        .obfs = false |
                                                        .transport = "udp" |
                                                        .udp = true
                                                else . end
                                        ) |
                                        ."proxy-groups" |= map(
                                                del(."policy-priority", ."prefer-asn", .uselightgbm, .collectdata, ._mihomoSmartPolicyPriority) |
                                                if .type == "smart" then .type = "url-test" else . end
                                        )
                                ' "$temporary" 2>/dev/null; then
                                        rm -f "$temporary"
                                        echo "Aster compatibility conversion failed; keeping the current configuration" >&2
                                        return 1
                                fi
                                if ! yq -e '
                                        (."allow-lan" == false) and
                                        (."bind-address" == "127.0.0.1") and
                                        (([.proxies[] | select(.type == "hysteria2" or .type == "smart")] | length) == 0) and
                                        (([."proxy-groups"[] | select(.type == "smart")] | length) == 0)
                                ' "$temporary" >/dev/null 2>&1; then
                                        rm -f "$temporary"
                                        echo "Aster compatibility conversion failed; keeping the current configuration" >&2
                                        return 1
                                fi
                                echo "Dedicated Aster feed unavailable; converted the compatible Mihomo feed" >&2
                        else
                                rm -f "$temporary"
                                echo "Aster and compatible Mihomo subscription downloads failed; keeping the current configuration" >&2
                                return 1
                        fi
                else
                        rm -f "$temporary"
                        echo "Mihomo subscription download failed; keeping the current configuration" >&2
                        return 1
                fi
        fi
        if ! validate_config "$temporary"; then
                rm -f "$temporary"
                echo "Mihomo subscription validation failed; keeping the current configuration" >&2
                return 1
        fi
        mv -f "$temporary" "$RUNTIME_DIRECTORY/subscription.yaml"
}

install_subscription() {
        local destination="$1" restart_daemon="$2"
        local staged="$RUNTIME_DIRECTORY/subscription.yaml"
        local directory had_previous
        [ -e "$staged" ] || {
                echo "No staged Mihomo subscription to install" >&2
                return 1
        }

        if [ -e "$destination" ] && cmp -s "$staged" "$destination"; then
                rm -f "$staged"
                echo "Mihomo subscription is unchanged"
                return 0
        fi

        directory="$(dirname "$destination")"
        temporary="$(mktemp "$directory/.subscription.XXXXXX")"
        backup="$(mktemp "$directory/.previous.XXXXXX")"
        trap 'rm -f "$temporary" "$backup"' EXIT

        had_previous=false
        if [ -e "$destination" ]; then
                cp -p "$destination" "$backup"
                had_previous=true
        fi

        install -m 0600 "$staged" "$temporary"
        mv -f "$temporary" "$destination"

        if [ "$restart_daemon" = true ] && ! systemctl restart mihomo.service >/dev/null 2>&1; then
                if "$had_previous"; then
                        mv -f "$backup" "$destination"
                else
                        rm -f "$destination"
                fi
                systemctl restart mihomo.service >/dev/null 2>&1 || true
                echo "Mihomo restart failed; restored the previous configuration" >&2
                return 1
        fi

        rm -f "$staged"
        echo "Mihomo subscription updated"
        trap - EXIT
        rm -f "$temporary" "$backup"
}

bootstrap_subscription() {
        local destination="$1"
        if fetch_subscription; then
                install_subscription "$destination" false
                return
        fi

        if [ -s "$destination" ] && validate_config "$destination"; then
                rm -f "$RUNTIME_DIRECTORY/subscription.yaml"
                echo "Using the existing valid Mihomo configuration" >&2
                return 0
        fi

        echo "No valid Mihomo configuration is available for startup" >&2
        return 1
}

case "$1" in
fetch)
        fetch_subscription
        ;;
bootstrap)
        bootstrap_subscription "$2"
        ;;
install)
        install_subscription "$2" true
        ;;
*)
        echo "Invalid Mihomo subscription update action" >&2
        exit 1
        ;;
esac
