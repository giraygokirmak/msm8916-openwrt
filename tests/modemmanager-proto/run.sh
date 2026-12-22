#!/usr/bin/env bash
# Tests for the ModemManager netifd proto qcom-soc provisioning path.
#
# Hardware-free: stub mmcli/qmicli/uci/netifd helpers, source the proto in
# INCLUDE_ONLY mode, and drive proto_modemmanager_setup / helper functions.
#
#   bash tests/modemmanager-proto/run.sh [--self-check]
#
# --self-check mutates the proto and requires the suite to notice.

set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
PROTO="${MODEMMANAGER_PROTO:-$ROOT/openwrt-overlay/feeds/packages/net/modemmanager/files/lib/netifd/proto/modemmanager.sh}"

PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '       %s\n' "$2"; }

# --- fixture -----------------------------------------------------------------

setup() {
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    mkdir -p "$TMP/bin"

    export LOG="$TMP/log"
    export CALLS="$TMP/calls"
    export STATE="$TMP/state"
    mkdir -p "$STATE"
    : > "$LOG"
    : > "$CALLS"

    # netifd helpers the proto calls.
    cat > "$TMP/bin/proto_notify_error" <<'EOF'
#!/bin/sh
printf 'proto_notify_error %s %s\n' "$1" "$2" >> "$CALLS"
EOF
    cat > "$TMP/bin/proto_block_restart" <<'EOF'
#!/bin/sh
printf 'proto_block_restart %s\n' "$1" >> "$CALLS"
EOF
    cat > "$TMP/bin/proto_set_available" <<'EOF'
#!/bin/sh
printf 'proto_set_available %s %s\n' "$1" "$2" >> "$CALLS"
EOF
    cat > "$TMP/bin/proto_init_update" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/proto_set_keep" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/proto_send_update" <<'EOF'
#!/bin/sh
printf 'proto_send_update %s\n' "$1" >> "$CALLS"
EOF
    cat > "$TMP/bin/proto_add_ipv4_address" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/proto_add_ipv4_route" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/proto_add_ipv6_address" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/proto_add_ipv6_route" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/proto_add_dns_server" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/proto_add_dynamic_defaults" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/proto_run_command" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/proto_kill_command" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/json_init" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/json_add_string" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/json_add_int" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/json_close_object" <<'EOF'
#!/bin/sh
:
EOF
    cat > "$TMP/bin/json_dump" <<'EOF'
#!/bin/sh
echo '{}'
EOF
    cat > "$TMP/bin/ubus" <<'EOF'
#!/bin/sh
exit 0
EOF
    cat > "$TMP/bin/dbus-send" <<'EOF'
#!/bin/sh
case "$*" in
    *GetNameOwner*) printf '   :1.42\n' ;;
    *) : ;;
esac
EOF
    cat > "$TMP/bin/logger" <<'EOF'
#!/bin/sh
shift 2 2>/dev/null || true
printf 'log %s\n' "$*" >> "$LOG"
EOF
    cat > "$TMP/bin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
    cat > "$TMP/bin/uci" <<'EOF'
#!/bin/sh
[ "${1:-}" = "-q" ] && shift
[ "${1:-}" = "get" ] || exit 0
case "${2:-}" in
    ufivoice.main.volte) printf '%s\n' "${VOLTE:-0}" ;;
    *) exit 1 ;;
esac
EOF

    # ModemManager state shared by mmcli invocations.
    cat > "$TMP/bin/mmcli" <<'EOF'
#!/bin/sh
KV="$MM_KV"
printf 'mmcli %s\n' "$*" >> "$LOG"
modem=""
bearer=""
outkv=0
for a in "$@"; do
    case "$a" in
        --modem=*) modem="${a#--modem=}" ;;
        --modem) ;;
        --bearer=*) bearer="${a#--bearer=}" ;;
        --bearer) ;;
        --output-keyvalue) outkv=1 ;;
        --3gpp-set-initial-eps-bearer-settings=*)
            echo "error: failed setting initial EPS bearer settings: Couldn't modify profile: DS profile error: invalid-parameter-length: QMI protocol error (81): 'ExtendedInternal'" >&2
            exit 1
            ;;
        --simple-disconnect|--enable|--set-power-state-low|--set-power-state-on|--set-allowed-modes=*|--set-preferred-mode=*)
            exit 0
            ;;
        --create-bearer=*)
            printf '   /org/freedesktop/ModemManager1/Bearer/7\n'
            exit 0
            ;;
        --3gpp-register-home|--3gpp-register-in-operator=*|--3gpp-set-packet-service-state=*)
            exit 0
            ;;
    esac
done
if [ -n "$KV" ] && [ -f "$KV" ]; then
    cat "$KV"
    exit 0
fi
if [ "$outkv" = 1 ]; then
    cat <<'KV'
modem.dbus-path : /org/freedesktop/ModemManager1/Modem/0
modem.generic.state : registered
modem.generic.bearers.length : 0
modem.generic.access-technologies.value[1] : lte
modem.generic.signal-quality.value : 70
modem.generic.device : /sys/devices/platform/soc/78b6000.serial1
modem.3gpp.operator-name : Carrier
modem.3gpp.operator-code : 28602
modem.3gpp.registration-state : home
modem.3gpp.packet-service-state : attached
sim.properties.imsi : 260066020153826
KV
    exit 0
fi
exit 0
EOF

    # qmicli stub backed by plain files in $STATE.
    cat > "$TMP/bin/qmicli" <<'EOF'
#!/bin/sh
printf 'qmicli %s\n' "$*" >> "$LOG"
profile="${PROFILE_APN:-}|${PROFILE_PDP:-ipv4-or-ipv6}|${PROFILE_AUTH:-none}|${PROFILE_USER:-}|${PROFILE_PASS:-}"
[ -f "$STATE/profile" ] && profile=$(cat "$STATE/profile")
def="${DEFAULT_PROFILE:-1}"
[ -f "$STATE/default" ] && def=$(cat "$STATE/default")
attach="${ATTACH_LIST:-3}"
[ -f "$STATE/attach" ] && attach=$(cat "$STATE/attach")
pending=""
[ -f "$STATE/pending" ] && pending=$(cat "$STATE/pending")
modify_ok="${MODIFY_OK:-1}"
modify_mode="${MODIFY_MODE:-store}"

case "$*" in
    *--wds-get-profile-list=3gpp*)
        IFS='|' read -r apn pdp auth user pass <<EOF2
$profile
EOF2
        printf 'Profile list retrieved:\n'
        printf '\t[%s] 3gpp - profile1\n' "$def"
        printf "\t\tAPN: '%s'\n" "$apn"
        printf "\t\tPDP type: '%s'\n" "$pdp"
        printf "\t\tUsername: '%s'\n" "$user"
        printf "\t\tPassword: '%s'\n" "$pass"
        printf "\t\tAuth: '%s'\n" "$auth"
        exit 0
        ;;
    *--wds-get-default-profile-number=3gpp*)
        printf 'Default profile number retrieved:\n'
        printf "\tDefault profile number: '%s'\n" "$def"
        exit 0
        ;;
    *--wds-get-lte-attach-pdn-list*)
        printf 'Attach PDN list retrieved:\n'
        printf "\tCurrent list: '%s'\n" "$attach"
        if [ -n "$pending" ]; then
            printf "\tPending list: '%s'\n" "$pending"
        else
            printf '\tPending list: n/a\n'
        fi
        exit 0
        ;;
    *--wds-get-lte-attach-parameters*)
        printf 'LTE attach parameters retrieved:\n'
        printf "\tAPN: '%s'\n" "${STALE_ATTACH_APN:-etisalat.ae}"
        printf '\tIP support type: ipv4\n'
        exit 0
        ;;
    *--wds-modify-profile=*)
        [ "$modify_ok" = 1 ] || { echo "error: couldn't modify profile: QMI protocol error (81)" >&2; exit 1; }
        arg=""
        for a in "$@"; do
            case "$a" in --wds-modify-profile=*) arg="${a#--wds-modify-profile=}" ;; esac
        done
        apn=$(printf '%s' "$arg" | sed -n 's/.*apn=\([^,]*\).*/\1/p')
        pdp=$(printf '%s' "$arg" | sed -n 's/.*pdp-type=\([^,]*\).*/\1/p')
        auth=$(printf '%s' "$arg" | sed -n 's/.*auth=\([^,]*\).*/\1/p')
        user=$(printf '%s' "$arg" | sed -n 's/.*username=\([^,]*\).*/\1/p')
        pass=$(printf '%s' "$arg" | sed -n 's/.*password=\([^,]*\).*/\1/p')
        case "$pdp" in IP) pdp=ipv4 ;; IPV6) pdp=ipv6 ;; IPV4V6) pdp=ipv4-or-ipv6 ;; esac
        lower=$(printf '%s' "$auth" | tr 'A-Z' 'a-z')
        if [ "$modify_mode" = store ]; then
            printf '%s|%s|%s|%s|%s\n' "$apn" "$pdp" "$lower" "$user" "$pass" > "$STATE/profile"
        fi
        echo "Profile successfully modified."
        exit 0
        ;;
    *--wds-set-default-profile-number=*)
        printf 'Default profile number updated\n'
        exit 0
        ;;
    *--wds-set-lte-attach-pdn-list=*)
        val="${a#*=}"
        for a in "$@"; do
            case "$a" in --wds-set-lte-attach-pdn-list=*) val="${a#--wds-set-lte-attach-pdn-list=}" ;; esac
        done
        echo "Attach PDN list update successfully requested"
        # UZ801 firmware applies the list only across a radio cycle; emulate the
        # delayed effect with a pending list that becomes current after cycle.
        if [ "${IMMEDIATE_ATTACH:-0}" = 1 ]; then
            printf '%s' "$val" > "$STATE/attach"
        else
            printf '%s' "$val" > "$STATE/pending"
        fi
        exit 0
        ;;
    *--uim-read-transparent=*)
        printf 'Successfully read information from the UIM:\n'
        printf 'Read result:\n'
        printf '\t%s\n' "${EF_IMSI_HEX:-08:29:06:60:06:02:51:83:62}"
        exit 0
        ;;
    *--nas-get-serving-system*)
        echo 'Serving system: registered'
        exit 0
        ;;
    *--nas-get-system-info*)
        echo 'System info: lte'
        exit 0
        ;;
esac
exit 0
EOF

    # Stub qmicli output uses a file-backed profile and attach list.  A radio
    # cycle promotes a pending attach list to the current one.
    cat > "$TMP/bin/qmicli-run" <<'EOF'
#!/bin/sh
EOF

    cat > "$TMP/bin/ls" <<'EOF'
#!/bin/sh
echo /dev/wwan0qmi0
EOF
    cat > "$TMP/bin/sleep" <<'EOF'
#!/bin/sh
# A radio power cycle promotes the pending attach list on this firmware.
[ -f "$STATE/pending" ] && mv "$STATE/pending" "$STATE/attach"
exit 0
EOF
    chmod +x "$TMP/bin"/*
    export PATH="$TMP/bin:$PATH"
    # Never let a cached QMI-81 marker leak between test cases.
    rm -f /tmp/modemmanager-qmi81-*
}

load_proto() {
    local p="$TMP/proto.sh"
    # The stock proto exits on hosts without OpenWrt's mmcli/pppd paths; the
    # suite stubs the functions those binaries would otherwise drive.
    sed -e '/^\[ -x \/usr\/bin\/mmcli \] || exit 0$/d' \
        -e '/^\[ -x \/usr\/sbin\/pppd \] || exit 0$/d' "$PROTO" > "$p"
    INCLUDE_ONLY=1 . "$p"
    # /usr/share/ModemManager/modemmanager.common is not in this repo.
    modemmanager_get_field() {
        printf '%s\n' "$1" | awk -F': ' -v k="$2" '$1 ~ ("^" k "[[:space:]]*$") { sub(/^[^:]*: /, ""); print; exit }'
    }
    modemmanager_get_multivalue_field() {
        printf '%s\n' "$1" | awk -F': ' -v k="$2" '$1 ~ ("^" k "[[:space:]]*$") { sub(/^[^:]*: /, ""); print; exit }'
    }
}

has()  { if grep -q -- "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3" "missing: $2"; fi; }
lacks() { if grep -q -- "$2" "$1" 2>/dev/null; then bad "$3" "unexpected: $2"; else ok "$3"; fi; }

# --- tests -------------------------------------------------------------------

# qcom-soc: init_epsbearer empty/no-op; WDS profile is provisioned with qmicli,
# mmcli initial EPS is never called, and failure never proto_block_restart.
t_qcom_provisions_profile_without_mmcli_eps() {
    setup
    ( load_proto
      json_get_vars() {
          case " $* " in *" apn "*) apn=Internet ;; esac
          case " $* " in *" iptype "*) iptype=ipv4v6 ;; esac
          case " $* " in *" device "*) device=qcom-soc ;; esac
          case " $* " in *" allowedauth "*) allowedauth= ;; esac
          case " $* " in *" username "*) username= ;; esac
          case " $* " in *" password "*) password= ;; esac
          case " $* " in *" init_epsbearer "*) init_epsbearer= ;; esac
          case " $* " in *" init_apn "*) init_apn= ;; esac
          case " $* " in *" init_user "*) init_user= ;; esac
          case " $* " in *" init_password "*) init_password= ;; esac
          case " $* " in *" init_iptype "*) init_iptype= ;; esac
          case " $* " in *" init_allowedauth "*) init_allowedauth= ;; esac
          case " $* " in *" allowedmode "*) allowedmode=4g ;; esac
          case " $* " in *" preferredmode "*) preferredmode= ;; esac
          case " $* " in *" plmn "*) plmn= ;; esac
          case " $* " in *" force_connection "*) force_connection= ;; esac
          case " $* " in *" pincode "*) pincode= ;; esac
          case " $* " in *" sourcefilter "*) sourcefilter= ;; esac
          case " $* " in *" metric "*) metric= ;; esac
          case " $* " in *" signalrate "*) signalrate= ;; esac
          case " $* " in *" allow_roaming "*) allow_roaming= ;; esac
      }
      # Connect path stubs: only provision + setup flow matter here.
      modemmanager_prepare_owned_bearer() { return 0; }
      modemmanager_connect_owned_bearer() { echo /org/freedesktop/ModemManager1/Bearer/7; return 0; }
      proto_modemmanager_setup modem ) >/dev/null 2>&1
    lacks "$LOG" "--3gpp-set-initial-eps-bearer-settings" \
        "qcom-soc never calls mmcli --3gpp-set-initial-eps-bearer-settings"
    has "$LOG" "--wds-modify-profile=3gpp,1,apn=Internet,pdp-type=IPV4V6" \
        "qcom-soc writes the UCI APN spelling into the default profile"
    has "$LOG" "--wds-set-default-profile-number=3gpp,1" \
        "qcom-soc pins the default profile number"
    has "$LOG" "--wds-set-lte-attach-pdn-list=1" \
        "qcom-soc points the LTE attach PDN list at the default profile"
    lacks "$CALLS" "proto_block_restart" \
        "successful provisioning never calls proto_block_restart"
}

# Case difference between UCI and profile must not rewrite the profile, and
# the UCI spelling is what gets written when a rewrite is needed.
t_case_insensitive_profile_comparison() {
    setup
    printf 'internet|ipv4-or-ipv6|none||\n' > "$STATE/profile"
    ( load_proto
      modemmanager_qmi_device() { echo /dev/wwan0qmi0; }
      modemmanager_provision_qcom_profile qcom-soc modem Internet ipv4v6 "" "" ""
    ) >/dev/null 2>&1
    lacks "$LOG" "--wds-modify-profile" \
        "a case-only APN difference does not rewrite the profile"

    setup
    printf 'etisalat.ae|ipv4|none|vodafone|vodafone\n' > "$STATE/profile"
    ( load_proto
      modemmanager_qmi_device() { echo /dev/wwan0qmi0; }
      modemmanager_provision_qcom_profile qcom-soc modem Internet ipv4v6 "" "" ""
    ) >/dev/null 2>&1
    has "$LOG" "apn=Internet,pdp-type=IPV4V6,auth=NONE,username=,password=" \
        "stale profile credentials are cleared and UCI APN spelling is kept"
}

# The WDS profile may be untouched while attach list/radio cycle still happen.
t_attach_list_applied_after_cycle() {
    setup
    printf 'internet|ipv4-or-ipv6|none||\n' > "$STATE/profile"
    export ATTACH_LIST=3
    ( load_proto
      modemmanager_qmi_device() { echo /dev/wwan0qmi0; }
      modemmanager_has_connected_ims() { return 1; }
      modemmanager_provision_qcom_profile qcom-soc modem internet ipv4v6 "" "" ""
    ) >/dev/null 2>&1
    has "$LOG" "--wds-set-lte-attach-pdn-list=1" "attach list is set even with a matching profile"
    has "$LOG" "--set-power-state-low" "radio is cycled to apply the attach list"
    [ "$(cat "$STATE/attach" 2>/dev/null)" = 1 ] &&
        ok "attach list verification reads the applied Current list" ||
        bad "attach list verification reads the applied Current list" "$(cat "$STATE/attach" 2>/dev/null)"
}

# While IMS is connected, the radio must not be cycled, but WDS writes still run.
t_ims_connected_skips_radio_cycle() {
    setup
    printf 'etisalat.ae|ipv4|none|vodafone|vodafone\n' > "$STATE/profile"
    export ATTACH_LIST=3
    ( load_proto
      modemmanager_qmi_device() { echo /dev/wwan0qmi0; }
      modemmanager_has_connected_ims() { return 0; }
      modemmanager_provision_qcom_profile qcom-soc modem internet ipv4v6 "" "" ""
    ) >/dev/null 2>&1
    lacks "$LOG" "--set-power-state-low" "IMS connected: no automatic radio cycle"
    has "$LOG" "--wds-modify-profile=3gpp,1,apn=internet" "IMS connected: profile is still written"
    has "$LOG" "--wds-set-lte-attach-pdn-list=1" "IMS connected: attach list is still written"
}

# Failure must return cleanly to netifd retry, never block/clear autostart.
t_failure_returns_error_without_block() {
    setup
    export MODIFY_OK=0
    rc=0
    ( load_proto
      modemmanager_qmi_device() { echo /dev/wwan0qmi0; }
      modemmanager_provision_qcom_profile qcom-soc modem internet ipv4v6 "" "" ""
    ) >/dev/null 2>&1 || rc=$?
    [ "$rc" -ne 0 ] && ok "provisioning failure returns non-zero" || bad "provisioning failure returns non-zero" "rc=$rc"
    lacks "$CALLS" "proto_block_restart" "provisioning failure never calls proto_block_restart"
    has "$CALLS" "proto_notify_error" "provisioning failure reports MM error to netifd"
    lacks "$LOG" "--set-power-state-low" "failed profile write does not power-cycle the modem"
}

# The verification must not trust --wds-get-lte-attach-parameters, which is
# stale on this firmware.
t_stale_attach_parameters_not_used_as_truth() {
    setup
    printf 'internet|ipv4-or-ipv6|none||\n' > "$STATE/profile"
    export ATTACH_LIST=1
    export STALE_ATTACH_APN=etisalat.ae
    rc=0
    ( load_proto
      modemmanager_qmi_device() { echo /dev/wwan0qmi0; }
      modemmanager_provision_qcom_profile qcom-soc modem internet ipv4v6 "" "" ""
    ) >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 0 ] && ok "stale attach parameters do not fail verification" ||
        bad "stale attach parameters do not fail verification" "rc=$rc"
    lacks "$LOG" "--set-power-state-low" "no radio cycle when profile/default/attach all verify"
}

# Diagnostics are emitted on a failed connection, including the required WDS,
# default, attach and NAS queries.
t_failure_diagnostics_logged() {
    setup
    ( load_proto
      modemmanager_qmi_device() { echo /dev/wwan0qmi0; }
      modemmanager_log_qmi_diag qcom-soc modem /dev/wwan0qmi0
    ) >"$TMP/diag" 2>&1
    has "$TMP/diag" "wds-get-profile-list=3gpp" "diagnostics include profile list"
    has "$TMP/diag" "wds-get-default-profile-number=3gpp" "diagnostics include default profile"
    has "$TMP/diag" "wds-get-lte-attach-pdn-list" "diagnostics include attach PDN list"
    has "$TMP/diag" "wds-get-lte-attach-parameters" "diagnostics include attach parameters"
    has "$TMP/diag" "nas-get-serving-system" "diagnostics include NAS serving"
    has "$TMP/diag" "nas-get-system-info" "diagnostics include NAS system info"
}

# Dummy IMSI is logged explicitly with the raw EF_IMSI value.
t_dummy_imsi_diagnostic() {
    setup
    export EF_IMSI_HEX="08:99:99:99:99:99:99:99:99"
    cat > "$STATE/mm" <<'EOF'
modem.generic.state : registered
sim.properties.imsi : 999999999999999
EOF
    ( load_proto
      modemmanager_qmi_device() { echo /dev/wwan0qmi0; }
      modemmanager_log_sim_identity qcom-soc modem "$(cat "$STATE/mm")"
    ) >"$TMP/simlog" 2>&1
    has "$TMP/simlog" "WARNING: dummy IMSI detected" "dummy IMSI warning is emitted"
    has "$TMP/simlog" "089999999999999999" "raw EF_IMSI is logged"
}

# Non-qcom devices keep mmcli init_epsbearer and do not enter the qcom QMI path.
t_non_qcom_unchanged() {
    setup
    rc=0
    ( load_proto
      modemmanager_init_epsbearer default some-modem "apn=internet" internet
    ) >"$TMP/eps" 2>&1 || rc=$?
    [ "$rc" -ne 0 ] && ok "mmcli EPS failure now returns non-zero" || bad "mmcli EPS failure now returns non-zero"
    lacks "$CALLS" "proto_block_restart" "mmcli EPS failure does not block restart"
    has "$TMP/eps" "QMI 81" "QMI 81 rejection is called out in the log"
}

# --- runner ------------------------------------------------------------------

run_suite() {
    echo "== modemmanager-proto =="
    t_qcom_provisions_profile_without_mmcli_eps
    t_case_insensitive_profile_comparison
    t_attach_list_applied_after_cycle
    t_ims_connected_skips_radio_cycle
    t_failure_returns_error_without_block
    t_stale_attach_parameters_not_used_as_truth
    t_failure_diagnostics_logged
    t_dummy_imsi_diagnostic
    t_non_qcom_unchanged
    echo
    printf '%d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]
}

self_check() {
    local mutant failed=0
    mutant="$(mktemp)"

    cp "$PROTO" "$mutant"
    sed -i 's/^modemmanager_provision_qcom_profile "\$device"/modemmanager_init_epsbearer "default" "$device"/' "$mutant"
    if MODEMANAGER_PROTO="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'qcom-soc calls mmcli initial EPS' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'qcom-soc calls mmcli initial EPS' caught"
    fi

    cp "$PROTO" "$mutant"
    sed -i 's/--wds-set-lte-attach-pdn-list="\${def}"/--wds-get-lte-attach-parameters/' "$mutant"
    if MODEMANAGER_PROTO="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'attach PDN list is not set' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'attach PDN list is not set' caught"
    fi

    cp "$PROTO" "$mutant"
    sed -i 's/apn_ci_equal()/apn_ci_equal() { return 1; }\n_old_apn_ci_equal()/' "$mutant"
    if MODEMANAGER_PROTO="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'APN comparison is case-sensitive' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'APN comparison is case-sensitive' caught"
    fi

    cp "$PROTO" "$mutant"
    sed -i 's/\[ "$ims_connected" = 0 \]/true/' "$mutant"
    if MODEMANAGER_PROTO="$mutant" bash "$0" >/dev/null 2>&1; then
        echo "  FAIL mutant 'radio cycles while IMS is connected' was not caught"
        failed=$((failed + 1))
    else
        echo "  ok   mutant 'radio cycles while IMS is connected' caught"
    fi

    rm -f "$mutant"
    return "$failed"
}

if [ "${1:-}" = "--self-check" ]; then
    echo "== self-check =="
    run_suite || exit 1
    echo
    self_check || exit 1
    echo "self-check passed"
    exit 0
fi

run_suite
