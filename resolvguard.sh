#!/bin/sh
##############################################################################
# ResolvGuard.sh
#
# Project Created: 2026-Oct-29 by @ExtremeFiretop
# Last Modified: 2026-Dec-02
#
# ResolvGuard™
# Official project: https://github.com/ExtremeFiretop/ResolvGuard
#
# Licensed under the GNU General Public License v3.0.
# Additional terms under GPLv3 Section 7 apply to covered material.
# See ADDITIONAL_TERMS.md.
#
# ResolvGuard™ is a project trademark.
# The GPLv3 license does not grant trademark rights. See TRADEMARKS.md.
##############################################################################
CONFIG_SCHEMA=5

set -u

## Set version for each Production Release ##
readonly SCRIPT_VERSION=0.2.4
readonly SCRIPT_VERSTAG="26120222"
readonly SCRIPT_NAME="ResolvGuard"
# RESOLVGUARD WEBUI ASSET ResolvGuard.asp
## Set to "master" for Production Releases ##
SCRIPT_BRANCH="dev"

# Run install from a staged download, or from the final script path. A normal
# first launch uses the same installation path before opening the SSH menu.
_RG_COMMAND="${1:-menu}"
SOURCE_DIR="$(CDPATH= cd -- "$(dirname "$0")" 2>/dev/null && pwd)"
SOURCE_FILE="$SOURCE_DIR/$(basename "$0")"
INSTALL_ROOT=/jffs/addons/ResolvGuard.d
ROOT="$SOURCE_DIR"
case "$_RG_COMMAND" in install|menu) ROOT="$INSTALL_ROOT" ;; esac
LAUNCH_DIR=/opt/bin
SETTINGS="$ROOT/config/settings.conf"
EXTRA_PROVIDERS="$ROOT/config/extra-providers.tsv"
CHECKS="$ROOT/config/checks.tsv"
RUNTIME=/tmp/resolvguard
PROVIDERS="$RUNTIME/providers.tsv"
STATE_DIR="$ROOT/state"
INSTALL_MARKER="$STATE_DIR/installation-complete"
# Separate onboarding completion from installation and DNS-switch authorization.
QUICK_SETUP_MARKER="$STATE_DIR/quick-setup-complete"
PREF_RULELIST="$STATE_DIR/preferred-rulelist"
PREF_PROVIDERS="$STATE_DIR/preferred-providers.tsv"
PREFERRED_SYNC="$STATE_DIR/preferred-sync-intent"
ACTIVE_POOL="$STATE_DIR/active-pool"
ACTIVE_RULELIST="$STATE_DIR/active-rulelist"
POOLS="$RUNTIME/pools.tsv"
# Volatile, per-member observations. No flash writes; scoped to current approved policy and WAN list.
MEMBER_HISTORY="$RUNTIME/member-health-history"
POLICY_APPROVAL="$STATE_DIR/policy-approval"
WAN_LOCK="$RUNTIME/rg-wan-lock"
CONFIG_LOCK="$RUNTIME/rg-config-lock"
MAINTENANCE_LOCK="$RUNTIME/rg-maintenance-priority"
SCHEDULE_MARKER="$STATE_DIR/monitoring-enabled"
AUTO_FAILOVER_MARKER="$STATE_DIR/automatic-failover-enabled"
SCHEDULE_JOB=ResolvGuardHealth
# Explicit opt-in for scheduled *observational* DNSSEC evidence. Never a WAN switch grant.
DNSSEC_MONITOR_MARKER="$STATE_DIR/dnssec-monitor-enabled"
DNSSEC_MONITOR_DATA="$RUNTIME/dnssec-monitor.tsv"
DNSSEC_MONITOR_INTERVAL=900
HOOK_DIR=/jffs/scripts
PENDING_TRANSACTION="$STATE_DIR/pending-transaction"
BOOT_REPORT="$STATE_DIR/boot-status"
RECOVERY_HOLD="$STATE_DIR/recovery-attention"
DIG=/opt/bin/dig
ENTWARE_OPKG=/opt/bin/opkg
STUBBY=/usr/sbin/stubby
# Firmware-local DNSMasq forwarding files. Internal constants, not user policy.
DNSMASQ_SERVERS=/tmp/resolv.dnsmasq
DNSMASQ_MAIN=/etc/dnsmasq.conf

# ResolvGuard manages the *gateway's* WAN Strict DoT and Stubby service, not
# the DNS forwarding performed by an AiMesh satellite. Firmware re_mode=1 is
# the authoritative AiMesh-node signal; sw_mode=1 requires router operation.
# Do not treat a stopped Stubby daemon as a node, or cfg_master=0 by itself as
# proof of one (standalone routers may have no active AiMesh controller).
# Keep this guard above configuration initialization: unsupported installs
# must not create files, Entware packages, hooks, cron jobs or WAN state.
_RequireGatewayRole_() {
  local mode mesh
  if ! mode="$(nvram get sw_mode 2>/dev/null)" ||
     ! mesh="$(nvram get re_mode 2>/dev/null)"; then
    printf '%s\n' 'ERROR: Cannot read ASUS router role; refusing ResolvGuard operation.' >&2
    return 1
  fi
  case "$mesh" in
    1)
      printf '%s\n' 'ERROR: ResolvGuard does not support AiMesh nodes (re_mode=1). Install it on the primary WAN router.' >&2
      return 1 ;;
    ''|0) : ;;
    *)
      printf 'ERROR: Unknown ASUS AiMesh role (re_mode=%s); refusing ResolvGuard operation.\n' "$mesh" >&2
      return 1 ;;
  esac
  case "$mode" in
    1) return 0 ;;
    3)
      printf '%s\n' 'ERROR: ResolvGuard requires router mode; access points and AiMesh nodes are unsupported (sw_mode=3).' >&2 ;;
    ''|*[!0-9]*)
      printf '%s\n' 'ERROR: ASUS router operation mode is unknown; refusing ResolvGuard operation.' >&2 ;;
    *)
      printf 'ERROR: Unsupported ASUS operation mode (sw_mode=%s); ResolvGuard requires the primary WAN router.\n' "$mode" >&2 ;;
  esac
  return 1
}

# Fast, side-effect-free admission before any configuration or dependency work.
# Existing node installations may still read status/help, and AMTM retains its
# offline probe; uninstall is intentionally refused rather than discarding
# enrolled WAN/recovery state while this device no longer owns gateway DNS.
case "$_RG_COMMAND" in
  help|-h|--help) : ;;
  status)
    _RequireGatewayRole_ || {
      printf '%s\n' 'ResolvGuard status: INACTIVE (unsupported router role; no DNS operations performed).'
      exit 0
    } ;;
  amtmupdate)
    [ "${2:-update}" = check ] || _RequireGatewayRole_ || exit 2 ;;
  startup|scheduled-check)
    _RequireGatewayRole_ || { printf '%s\n' 'SKIP: unsupported router role; no ResolvGuard monitoring or WAN changes.'; exit 0; } ;;
  schedule)
    [ "${2:-status}" = disable ] || _RequireGatewayRole_ || exit 2 ;;
  policy)
    [ "${2:-status}" = revoke ] || _RequireGatewayRole_ || exit 2 ;;
  webui) _RequireGatewayRole_ || exit 2 ;;
  *) _RequireGatewayRole_ || exit 2 ;;
esac

# Choose the firmware's active production Stubby YAML when initializing a new
# installation. 3006 may use stubby-0.yml, while 3004 commonly uses stubby.yml.
# Do not change a saved Integration Settings override on subsequent launches.
# Optional arguments only facilitate offline testing with harmless fixture paths.
_DetectProductionStubbyConfig_() {
  local primary legacy proc_root proc_file args binary

  primary="${1:-/etc/stubby/stubby-0.yml}"
  legacy="${2:-/etc/stubby/stubby.yml}"
  proc_root="${3:-/proc}"

  # Only consult the running process when both firmware layouts are present.
  # The daemon's -C argument is more reliable than the firmware generation.
  if [ -r "$primary" ] && [ -r "$legacy" ]; then
    for proc_file in "$proc_root"/[0-9]*/cmdline; do
      if [ ! -r "$proc_file" ]; then
        continue
      fi

      if ! args="$(tr '\000' ' ' < "$proc_file" 2>/dev/null)"; then
        continue
      fi

      binary="${args%% *}"
      case "$binary" in
        */stubby|stubby)
          # This is the running Stubby process; inspect its active YAML path.
          ;;
        *)
          continue
          ;;
      esac

      case " $args " in
        *" -C $primary "*)
          printf '%s\n' "$primary"
          return 0
          ;;
        *" -C $legacy "*)
          printf '%s\n' "$legacy"
          return 0
          ;;
      esac
    done
  fi

  # Normally only one of these two files exists on the router.
  if [ -r "$primary" ]; then
    printf '%s\n' "$primary"
    return 0
  fi

  if [ -r "$legacy" ]; then
    printf '%s\n' "$legacy"
    return 0
  fi

  # Preserve the historical default when neither file is available.
  # Normal prerequisite validation still rejects a missing production YAML.
  printf '%s\n' "$primary"
}

# A fresh install needs only this script. Create missing config files here, not
# in the package or updater. Existing files are never edited, truncated or
# replaced; a dangerous path (symlink, directory, unreadable file) is refused.
# Build every default as a private, complete temporary file and hardlink it
# into place, so a concurrent invocation cannot overwrite an existing file.
_CreateMissingConfigFile_() {
  local name dest staged default_stubby
  name="$1"
  dest="$ROOT/config/$name"
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    if [ -f "$dest" ] && [ ! -L "$dest" ] && [ -r "$dest" ]; then
      return 0
    fi
    printf 'ERROR: Unsafe existing configuration path: %s\n' "$dest" >&2
    return 1
  fi
  staged="$ROOT/config/.resolvguard-default-$name.$$"
  if [ -e "$staged" ] || [ -L "$staged" ]; then
    printf 'ERROR: Configuration staging path is occupied: %s\n' "$staged" >&2
    return 1
  fi
  if ! (umask 077; set -C; case "$name" in
    settings.conf)
      default_stubby="$(_DetectProductionStubbyConfig_)" || exit 1
      cat <<RG_SETTINGS_DEFAULT
FAIL_THRESHOLD=2
RECOVERY_THRESHOLD=3
TIMEOUT_SECONDS=5
CA_FILE=/etc/ssl/certs/ca-certificates.crt
WAN_STUBBY_CONFIG=$default_stubby

SCHEDULE_INTERVAL_MINUTES=1
FAST_CONFIRM_SECONDS=7
BOOT_MIN_UPTIME_SECONDS=120
SYSLOG_HEALTH_INTERVAL_MINUTES=0
RG_SETTINGS_DEFAULT
      ;;
    checks.tsv) cat <<'RG_CHECKS_DEFAULT'
# hostname|record_type|expected_rcode|expected_answer_count|expected_record_data_or_dash
a.root-servers.net|A|NOERROR|AT_LEAST_1|-
RG_CHECKS_DEFAULT
      ;;
    extra-providers.tsv) cat <<'RG_PROVIDERS_DEFAULT'
# Optional independent backup resolvers (add using Quick Setup or Advanced Options).
# resolver_id|IPv4_or_IPv6|TLS_authentication_hostname|upstream_TLS_port
# google1|8.8.8.8|dns.google|853
# google2|8.8.4.4|dns.google|853
# quad9v6|2620:fe::fe|dns.quad9.net|853
RG_PROVIDERS_DEFAULT
      ;;
    *) exit 1 ;;
  esac > "$staged"); then
    rm -f "$staged"
    printf 'ERROR: Could not create default config: %s\n' "$name" >&2
    return 1
  fi
  if ln "$staged" "$dest" 2>/dev/null; then
    rm -f "$staged" || return 1
    printf '%sCONFIG INITIALIZED:%s %s\n' "${RG_GREEN:-}" "${RG_RESET:-}" "$dest"
    return 0
  fi
  rm -f "$staged"
  # If another ResolvGuard invocation created this file first, honor it.
  if [ -f "$dest" ] && [ ! -L "$dest" ] && [ -r "$dest" ]; then
    return 0
  fi
  printf 'ERROR: Could not safely initialize config: %s\n' "$dest" >&2
  return 1
}

_InitializeMissingConfiguration_() {
  local dir
  dir="$ROOT/config"
  if [ -L "$dir" ] || { [ -e "$dir" ] && [ ! -d "$dir" ]; }; then
    printf 'ERROR: Unsafe configuration directory: %s\n' "$dir" >&2
    return 1
  fi
  if [ ! -d "$dir" ]; then
    (umask 077; mkdir "$dir") 2>/dev/null || [ -d "$dir" ] || {
      printf 'ERROR: Could not create configuration directory: %s\n' "$dir" >&2
      return 1
    }
    [ ! -L "$dir" ] || {
      printf 'ERROR: Configuration directory became a symlink: %s\n' "$dir" >&2
      return 1
    }
  fi
  _CreateMissingConfigFile_ settings.conf &&
    _CreateMissingConfigFile_ checks.tsv &&
    _CreateMissingConfigFile_ extra-providers.tsv
}

# Preserve AMTM's offline, read-only capability probe even on an installation
# whose config directory has not yet been initialized. All other entry points
# initialize only genuinely missing files before settings are sourced.
if [ "${1:-}" = amtmupdate ] && [ "${2:-}" = check ]; then
  [ "$ROOT" = "$INSTALL_ROOT" ] && [ -f "$ROOT/resolvguard.sh" ] &&
    [ ! -L "$ROOT/resolvguard.sh" ] &&
    [ -f "$INSTALL_MARKER" ] && [ ! -L "$INSTALL_MARKER" ] &&
    grep -Fx "ResolvGuard installation complete (schema $CONFIG_SCHEMA)" "$INSTALL_MARKER" >/dev/null 2>&1 && exit 0
  exit 1
fi
# No installer side effects (including config initialization) until the
# installation prerequisites are checked. Existing installations retain the
# normal missing-config repair behavior on ordinary commands.
case "$_RG_COMMAND" in
  install|help|-h|--help) : ;;
  menu) if [ ! -f "$INSTALL_MARKER" ] || [ -L "$INSTALL_MARKER" ]; then
      :
    else
      _InitializeMissingConfiguration_ || exit 2
    fi ;;
  *) _InitializeMissingConfiguration_ || exit 2 ;;
esac
if [ -r "$SETTINGS" ] && [ ! -L "$SETTINGS" ]; then
  . "$SETTINGS"
else
  case "$_RG_COMMAND" in
    install|menu|help|-h|--help) : ;;
    *) echo "Missing or unsafe settings $SETTINGS" >&2; exit 2 ;;
  esac
fi
: "${FAIL_THRESHOLD:=2}" "${RECOVERY_THRESHOLD:=3}" \
  "${TIMEOUT_SECONDS:=5}" \
  "${CA_FILE:=/etc/ssl/certs/ca-certificates.crt}" \
  "${WAN_STUBBY_CONFIG:=$(_DetectProductionStubbyConfig_)}" \
  "${SCHEDULE_INTERVAL_MINUTES:=1}" "${FAST_CONFIRM_SECONDS:=7}" \
  "${BOOT_MIN_UPTIME_SECONDS:=120}" \
  "${SYSLOG_HEALTH_INTERVAL_MINUTES:=0}"

# Older Merlin (e.g. 3004.388.x) uses stubby.yml. If the newer default
# doesn't exist, use the older firmware path without creating any symlink or
# editing firmware-managed files. Respect explicitly configured other paths.
if [ "$WAN_STUBBY_CONFIG" = /etc/stubby/stubby-0.yml ] &&
   [ ! -r "$WAN_STUBBY_CONFIG" ] && [ -r /etc/stubby/stubby.yml ]; then
  WAN_STUBBY_CONFIG=/etc/stubby/stubby.yml
fi

# MerlinAU-style release channels. The repository's production branch is
# named main; accept the familiar SCRIPT_BRANCH=master alias for stable builds.
# Stable updates use version-pinned GitHub Release assets; development updates
# use the raw dev branch and SCRIPT_VERSTAG for same-version build revisions.
readonly SCRIPT_URL_BASE='https://raw.githubusercontent.com/ExtremeFiretop/ResolvGuard'
readonly RELEASE_URL_BASE='https://github.com/ExtremeFiretop/ResolvGuard/releases/download'
readonly RELEASE_INSTALL_ASSET="${SCRIPT_NAME}-install.sh"
readonly RELEASE_UPDATE_ASSET="${SCRIPT_NAME}-update.sh"
case "$SCRIPT_BRANCH" in
  dev)
    UPDATE_CHANNEL=development
    SCRIPT_URL_REPO="${SCRIPT_URL_BASE}/refs/heads/dev"
    ;;
  master|main)
    UPDATE_CHANNEL=stable
    SCRIPT_URL_REPO="${SCRIPT_URL_BASE}/refs/heads/main"
    ;;
  *)
    printf 'ERROR: Unsupported SCRIPT_BRANCH: %s\n' "$SCRIPT_BRANCH" >&2
    exit 2
    ;;
esac
readonly SCRIPT_URL_REPO
readonly UPDATE_CHANNEL
readonly UPDATE_MANIFEST_URL="${SCRIPT_URL_REPO}/version.txt"
readonly UPDATE_DEV_SCRIPT_URL="${SCRIPT_URL_REPO}/resolvguard.sh"

umask 077
mkdir -p "$RUNTIME/states" || exit 1
chmod 700 "$RUNTIME" || exit 1

_Say_() { printf '%s\n' "$*"; }
_LogEvent_() {
  local severity
  severity="$1"; shift
  _Say_ "$*"
  logger -t ResolvGuard -p "user.$severity" "$*" >/dev/null 2>&1 ||
    logger -t ResolvGuard "$*" >/dev/null 2>&1 || :
}
_LogEventOnce_() {
  local key note current staged
  key="$1"; note="$2"
  current=''
  [ ! -L "$RUNTIME/syslog-health-state" ] || return 1
  [ ! -r "$RUNTIME/syslog-health-state" ] || current="$(cat "$RUNTIME/syslog-health-state" 2>/dev/null)"
  [ "$current" != "$key" ] || return 0
  case "$key:$current" in degraded-*:no-backup-*) return 0;; esac
  staged="$RUNTIME/syslog-health-state.new.$$"
  (umask 077; printf '%s\n' "$key" > "$staged") && mv "$staged" "$RUNTIME/syslog-health-state" || return 1
  _LogEvent_ warning "$note"
}
_LogHealthRecovered_() {
  if [ -s "$RUNTIME/syslog-health-state" ] && [ ! -L "$RUNTIME/syslog-health-state" ]; then
    rm -f "$RUNTIME/syslog-health-state" || return 1
    _LogEvent_ notice "$1"
  fi
}
_LogHealthyHeartbeat_() {
  local now then seconds staged
  [ "$SYSLOG_HEALTH_INTERVAL_MINUTES" -gt 0 ] || return 0
  now="$(date +%s 2>/dev/null)" || return 0
  case "$now" in ''|*[!0-9]*) return 0;; esac
  then='0'
  if [ -f "$RUNTIME/last-healthy-syslog" ] && [ ! -L "$RUNTIME/last-healthy-syslog" ]; then
    then="$(cat "$RUNTIME/last-healthy-syslog" 2>/dev/null)"
  fi
  case "$then" in ''|*[!0-9]*) then=0;; esac
  seconds=$((SYSLOG_HEALTH_INTERVAL_MINUTES * 60))
  [ "$now" -lt "$then" ] || [ "$((now - then))" -ge "$seconds" ] || return 0
  staged="$RUNTIME/last-healthy-syslog.new.$$"
  (umask 077; printf '%s\n' "$now" > "$staged") && mv "$staged" "$RUNTIME/last-healthy-syslog" || return 1
  _LogEvent_ info "DNS HEALTHY: preferred WAN Strict DoT checks passed (heartbeat ${SYSLOG_HEALTH_INTERVAL_MINUTES}m)"
}
_Fail_() { _Say_ "ERROR: $*" >&2; return 1; }
# Explicit [y/N]: empty means No; unknown answers are never interpreted
# as consent or refusal. Re-prompt instead of terminating the operation.
_ConfirmYesNo_() {
  local response
  _SetMenuPalette_
  while :; do
    printf '\n  %s%s%s %s[y/N]%s: ' "$RG_BOLD" "$1" "$RG_RESET" "$RG_CYAN" "$RG_RESET"
    IFS= read -r response || return 1
    printf '\n'
    case "$response" in
      [Yy]|[Yy][Ee][Ss]) return 0 ;;
      ''|[Nn]|[Nn][Oo]|[Ee]|[Ee][Xx][Ii][Tt])
        [ "${2:-}" = quiet ] || _Say_ '  Cancelled.'
        return 1 ;;
      *) _Say_ '  Please answer y/yes or n/no (e/exit cancels).' ;;
    esac
  done
}
_IsValidID_() { case "$1" in ''|*[!A-Za-z0-9_-]*) return 1;; *) return 0;; esac; }
_IsValidDomain_() {
  printf '%s\n' "$1" | LC_ALL=C grep -Eq '^[A-Za-z0-9-]+([.][A-Za-z0-9-]+)*$'
}
_IsValidIPv4_() {
  case "$1" in ''|*[!0-9.]*|.*|*..*|*.) return 1;; esac
  echo "$1" | awk -F. 'NF!=4 {exit 1} {for(i=1;i<=4;i++) if($i=="" || $i !~ /^[0-9]+$/ || $i>255 || $i<0) exit 1; exit 0}'
}
# Validate IPv6 in POSIX awk (BusyBox ash/dash compatible; no Python,
# ipcalc, external networking, or GNU awk extensions required).
# Supports :: compression and an IPv4-embedded tail. Zone IDs and brackets
# are deliberately not accepted in resolver identity fields: scoped link-local
# addresses cannot be safely represented as firmware-wide DoT upstreams.
_IsValidIPv6_() {
  printf '%s\n' "$1" | LC_ALL=C awk '
    # A dotted-decimal tail occupies two IPv6 groups.
    function valid_ipv4_tail(address, octets, count, i) {
      count = split(address, octets, ".")
      if (count != 4) {
        return 0
      }

      for (i = 1; i <= 4; i++) {
        if (octets[i] == "" || octets[i] !~ /^[0-9]+$/) {
          return 0
        }
        if (length(octets[i]) > 3 || octets[i] + 0 > 255) {
          return 0
        }
      }

      return 1
    }

    function valid_ipv6(address, normalized, parts, count, i,
                        groups, compressed, embedded) {
      if (address !~ /^[0-9a-fA-F:.]+$/) {
        return 0
      }
      if (index(address, ":") == 0 || address ~ /:::/) {
        return 0
      }
      if (address ~ /^:[^:]/ || address ~ /[^:]:$/) {
        return 0
      }

      # Represent the single allowed :: compression marker as one field.
      normalized = address
      compressed = gsub(/::/, "@", normalized)
      if (compressed > 1) {
        return 0
      }
      gsub(/@/, ":@:", normalized)
      sub(/^:/, "", normalized)
      sub(/:$/, "", normalized)

      count = split(normalized, parts, ":")
      groups = 0
      embedded = 0
      for (i = 1; i <= count; i++) {
        if (parts[i] == "@") {
          continue
        }
        if (parts[i] == "") {
          return 0
        }

        if (index(parts[i], ".")) {
          if (i != count || !valid_ipv4_tail(parts[i])) {
            return 0
          }
          embedded++
          groups += 2
        } else {
          if (length(parts[i]) > 4 || parts[i] !~ /^[0-9a-fA-F]+$/) {
            return 0
          }
          groups++
        }
      }

      if (embedded > 1) {
        return 0
      }
      if (compressed) {
        return groups < 8
      }
      return groups == 8
    }

    {
      if (!valid_ipv6($0)) {
        exit 1
      }
      valid = 1
    }

    END {
      if (!valid) {
        exit 1
      }
    }
  '
}
_IsValidIP_() {
  if _IsValidIPv4_ "$1"; then
    return 0
  fi

  _IsValidIPv6_ "$1"
}
_IsValidPort_() {
  case "$1" in ''|*[!0-9]*) return 1;; esac
  [ "$1" -gt 1024 ] && [ "$1" -le 65535 ]
}
_IsValidRecordType_() {
  printf '%s\n' "$1" | LC_ALL=C grep -Eq '^[A-Z][A-Z0-9]{0,15}$'
}
# Health-check policy must name a registered, meaningful DNS RR type.
# Probe/inspection retains its separate generic record-type syntax check.
# Explicit list prevents typo types (e.g. AAAAA) from becoming active policy.
_IsSupportedHealthRecordType_() {
  case "$1" in
    A|AAAA|AFSDB|APL|CAA|CDNSKEY|CDS|CERT|CNAME|CSYNC|DHCID|DNAME|DNSKEY|DS|HINFO|HIP|HTTPS|IPSECKEY|KX|LOC|MX|NAPTR|NS|NSEC|NSEC3|NSEC3PARAM|OPENPGPKEY|PTR|RP|RRSIG|SMIMEA|SOA|SPF|SRV|SSHFP|SVCB|TLSA|TXT|URI|ZONEMD) return 0 ;;
    *) return 1 ;;
  esac
}
_IsValidRCODE_() {
  printf '%s\n' "$1" | LC_ALL=C grep -Eq '^[A-Z][A-Z0-9_]{0,31}$'
}
_IsValidAnswerCount_() {
  case "$1" in ANY) return 0;; ''|*[!0-9]*) return 1;; *) return 0;; esac
}

# DNS-check answer constraints are distinct from numeric monitoring thresholds.
# AT_LEAST_1 requires a real answer record of the requested DNS type; the
# packet's total ANSWER count alone can also include CNAME records.
_IsValidDNSAnswerCount_() {
  case "$1" in
    AT_LEAST_1)
      return 0
      ;;
    *)
      _IsValidAnswerCount_ "$1"
      ;;
  esac
}

_ParseWANUpstreams_() {
  if [ ! -r "$WAN_STUBBY_CONFIG" ]; then
    _Fail_ "WAN Strict DoT (Stubby) configuration missing or unreadable: $WAN_STUBBY_CONFIG"
    _Say_ '  ResolvGuard requires router-managed authenticated DNS-over-TLS resolvers.' >&2
    _Say_ '  Check the WAN DNS Privacy settings, configured DoT servers, and active Stubby YAML path.' >&2
    _Say_ '  Without a router-managed WAN DoT pool, there are no supported upstreams to monitor.' >&2
    return 1
  fi
  awk '
    function trim(s) {
      sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s)
      sub(/[ \t]+#.*/, "", s)
      gsub(/^\047|\047$/, "", s); gsub(/^"|"$/, "", s)
      return s
    }
    function emit() { if (ip != "") print ip "|" tls "|" port }
    /^[ \t]*upstream_recursive_servers:[ \t]*(#.*)?$/ {inside=1; next}
    inside && /^[A-Za-z_][A-Za-z_0-9-]*:/ {emit(); inside=0; exit}
    inside && /^[ \t]*-[ \t]*address_data:[ \t]*/ {
      emit(); ip=$0; sub(/^.*address_data:[ \t]*/, "", ip); ip=trim(ip)
      tls=""; port="853"; next
    }
    inside && /^[ \t]*tls_auth_name:[ \t]*/ {
      tls=$0; sub(/^.*tls_auth_name:[ \t]*/, "", tls); tls=trim(tls); next
    }
    inside && /^[ \t]*tls_port:[ \t]*/ {
      port=$0; sub(/^.*tls_port:[ \t]*/, "", port); port=trim(port); next
    }
    END { if (inside) emit() }
  ' "$WAN_STUBBY_CONFIG"
}

# Runtime provider inventory is ID|IP|TLS-name|TLS-port. Existing saved preferred
# snapshots retain their historical five-field format; the obsolete fourth
# (localhost probe port) is never used or allocated for direct DoT.
_PrepareProviders_() {
  local tmp raw id ip host tlsport extra n
  tmp="$PROVIDERS.new.$$"
  raw="$RUNTIME/discovered-$$"
  : > "$tmp" || return 1
  if [ -r "$PREF_PROVIDERS" ]; then
    if ! _ValidatePreferredSnapshot_; then
      _Fail_ 'Saved preferred DNS snapshot is incomplete or invalid (possibly from an IPv4-only version); automatic switching is blocked. Restore/re-enroll with the complete dual-stack router configuration.'
      rm -f "$tmp"
      return 1
    fi
    # Ignore only the legacy local listener port. Preserve every saved server
    # address, TLS identity, TLS port and original order.
    awk -F'|' 'BEGIN {OFS="|"} {print $1,$2,$3,$5}' "$PREF_PROVIDERS" > "$tmp" || {
      rm -f "$tmp"; return 1;
    }
  else
    _ParseWANUpstreams_ > "$raw" || { rm -f "$tmp" "$raw"; return 1; }
    n=0
    while IFS='|' read -r ip host tlsport extra; do
      [ -n "$ip" ] || continue
      if ! _IsValidIP_ "$ip"; then
        _Fail_ "Invalid WAN IPv4/IPv6 upstream address: $ip; refusing incomplete preferred DNS enrollment"
        rm -f "$tmp" "$raw"
        return 1
      fi
      _IsValidDomain_ "$host" || { _Fail_ "Invalid WAN TLS identity for $ip"; rm -f "$tmp" "$raw"; return 1; }
      _IsValidTLSPort_ "$tlsport" || { _Fail_ "Invalid WAN TLS port for $ip"; rm -f "$tmp" "$raw"; return 1; }
      if awk -F'|' -v i="$ip" -v h="$host" -v p="$tlsport" '$2==i && $3==h && $4==p {found=1} END{exit !found}' "$tmp"; then
        continue
      fi
      n=$((n+1))
      printf 'wan%s|%s|%s|%s\n' "$n" "$ip" "$host" "$tlsport" >> "$tmp" || {
        rm -f "$tmp" "$raw"; return 1;
      }
    done < "$raw"
    rm -f "$raw"
  fi
  if [ -r "$EXTRA_PROVIDERS" ]; then
    while IFS='|' read -r id ip host tlsport extra; do
      case "$id" in ''|\#*) continue;; esac
      tlsport="${tlsport:-853}"
      if awk -F'|' -v i="$ip" -v h="$host" -v p="$tlsport" '$2==i && $3==h && $4==p {found=1} END{exit !found}' "$tmp"; then
        _Say_ "NOTICE: extra resolver $id duplicates an existing endpoint; skipping" >&2
        continue
      fi
      printf '%s|%s|%s|%s\n' "$id" "$ip" "$host" "$tlsport" >> "$tmp" || {
        rm -f "$tmp"; return 1;
      }
    done < "$EXTRA_PROVIDERS"
  fi
  [ -s "$tmp" ] || { _Fail_ 'No usable WAN DoT providers discovered'; rm -f "$tmp"; return 1; }
  mv "$tmp" "$PROVIDERS"
}

_IsValidTLSPort_() { case "$1" in ''|*[!0-9]*) return 1;; esac; [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }
_GetProviderInfo_() {
  awk -F'|' -v name="$1" '$1==name {print; found=1; exit} END {if(!found) exit 1}' "$PROVIDERS"
}

_DiscoverResolvers_() {
  local enabled profile
  _SyncPreferredWAN_ || return 1
  _PrepareProviders_ || return 1
  _Say_ "WAN Stubby config: $WAN_STUBBY_CONFIG"
  enabled="$(_ReadNVRAM_ dnspriv_enable)" && profile="$(_ReadNVRAM_ dnspriv_profile)" || {
    _Fail_ 'Unable to read WAN DNS Privacy settings'; return 1;
  }
  _Say_ "WAN DNS Privacy (NVRAM): enabled=$enabled profile=$profile"
  _Say_ 'NOTE: ResolvGuard-managed probes always use authenticated TLS even if WAN is opportunistic.'
  _Say_ 'Discovered providers (id|upstream|TLS_name|upstream_TLS_port):'
  cat "$PROVIDERS"
}

_ValidateConfiguration_() {
  local count id ip hostname tlsport extra duplicates qname qtype rcode answers expected
  _PrepareProviders_ || return 1
  [ -r "$CHECKS" ] && [ -r "$EXTRA_PROVIDERS" ] || {
    _Fail_ 'Missing DNS health checks or backup resolver configuration'; return 1;
  }
  awk -F'|' '$1 !~ /^#/ && $1 != "" && NF!=4 {exit 1}' "$EXTRA_PROVIDERS" || {
    _Fail_ 'Invalid backup provider format (expected ID|IPv4-or-IPv6|TLS-name|TLS-port)'; return 1;
  }
  _IsValidAnswerCount_ "$FAIL_THRESHOLD" && [ "$FAIL_THRESHOLD" -ge 1 ] || { _Fail_ 'FAIL_THRESHOLD must be positive'; return 1; }
  _IsValidAnswerCount_ "$RECOVERY_THRESHOLD" && [ "$RECOVERY_THRESHOLD" -ge 1 ] || { _Fail_ 'RECOVERY_THRESHOLD must be positive'; return 1; }
  case "$SCHEDULE_INTERVAL_MINUTES" in 1|2|5|10|15|20|30|60) : ;; *) _Fail_ 'Invalid monitoring interval'; return 1;; esac
  case "$FAST_CONFIRM_SECONDS" in ''|*[!0-9]*) _Fail_ 'FAST_CONFIRM_SECONDS must be numeric'; return 1;; esac
  [ "$FAST_CONFIRM_SECONDS" -le 15 ] || { _Fail_ 'FAST_CONFIRM_SECONDS exceeds 15 seconds'; return 1; }
  [ "$FAST_CONFIRM_SECONDS" -eq 0 ] || [ "$FAIL_THRESHOLD" -ge 2 ] || {
    _Fail_ 'Fast confirmation requires failure threshold >= 2'; return 1;
  }
  case "$BOOT_MIN_UPTIME_SECONDS" in ''|*[!0-9]*) _Fail_ 'Invalid boot warmup'; return 1;; esac
  [ "$BOOT_MIN_UPTIME_SECONDS" -le 3600 ] || { _Fail_ 'Boot warmup exceeds 3600 seconds'; return 1; }
  case "$SYSLOG_HEALTH_INTERVAL_MINUTES" in 0|15|30|60) :;; *) _Fail_ 'Invalid syslog heartbeat interval'; return 1;; esac
  case "$TIMEOUT_SECONDS" in 1|2|3|4|5|6|7|8|9|10|11|12|13|14|15) :;; *) _Fail_ 'Invalid DNS timeout'; return 1;; esac
  awk -F'|' '$1 !~ /^#/ && $1 != "" {if(seen[$1]++) exit 1}' "$EXTRA_PROVIDERS" || {
    _Fail_ 'Duplicate backup resolver IDs'; return 1;
  }
  count=0
  while IFS='|' read -r id ip hostname tlsport extra; do
    case "$id" in ''|\#*) continue;; esac
    _IsValidID_ "$id" && _IsValidIP_ "$ip" && _IsValidDomain_ "$hostname" &&
      _IsValidTLSPort_ "$tlsport" && [ -z "${extra:-}" ] || {
      _Fail_ "Invalid resolver: $id"; return 1;
    }
    duplicates="$(awk -F'|' -v i="$id" '$1==i {n++} END{print n+0}' "$PROVIDERS")"
    [ "$duplicates" -eq 1 ] || { _Fail_ "Duplicate resolver ID: $id"; return 1; }
    count=$((count+1))
  done < "$PROVIDERS"
  [ "$count" -gt 0 ] || { _Fail_ 'No valid upstream resolvers'; return 1; }
  awk -F'|' '$1 !~ /^#/ && $1 != "" {if (NF!=5 || seen[$1 "|" $2]++) exit 1; n++} END{if(n==0) exit 1}' "$CHECKS" || {
    _Fail_ 'DNS policy is empty, has duplicate hostname/type checks, or contains malformed rows'; return 1;
  }
  while IFS='|' read -r qname qtype rcode answers expected extra; do
    case "$qname" in ''|\#*) continue;; esac
    [ -z "${extra:-}" ] && _IsValidDomain_ "$qname" && _IsSupportedHealthRecordType_ "$qtype" &&
      _IsValidRCODE_ "$rcode" && _IsValidDNSAnswerCount_ "$answers" && _IsSafeToken_ "$expected" || {
      _Fail_ "Invalid DNS health check: $qname $qtype"; return 1;
    }
  done < "$CHECKS"
  _Say_ 'Configuration validated.'
}

# Use the existing Entware dig binary for direct, per-upstream authenticated DoT.
# Require an actual response over the expected TLS server, not just dig's exit
# status: some BIND 9.20 builds return 0 for certificate failures without a
# DNS response. No fallback to plaintext DNS is permitted.
_RunAuthenticatedDoTQuery_() {
  local id hostname record_type output provider ip tls_name tls_port extra status
  id="$1"; hostname="$2"; record_type="$3"; output="$4"

  # Health policy must see answer records only. The interactive Inspector
  # intentionally retains authority and additional information for diagnosis.
  # Both modes retain +stats for the exact upstream IP/port/TLS marker.
  case "${5:-health}" in
    health) set -- +noall +comments +answer +stats ;;
    inspection) set -- +noall +comments +answer +authority +additional +stats ;;
    dnssec) set -- +dnssec +noall +comments +answer +stats ;;
    dnssec-cd) set -- +dnssec +cdflag +noall +comments +answer +stats ;;
    *) return 1 ;;
  esac

  provider="$(_GetProviderInfo_ "$id")" || return 1
  IFS='|' read -r id ip tls_name tls_port extra <<EOF_RG_DIRECT_DOT
$provider
EOF_RG_DIRECT_DOT
  [ -z "${extra:-}" ] && _IsValidIP_ "$ip" &&
    _IsValidDomain_ "$tls_name" && _IsValidTLSPort_ "$tls_port" &&
    [ -r "$CA_FILE" ] && [ -x "$DIG" ] || return 1

  # Always target a literal address. Never resolve TLS names through the
  # router's production DNS or silently retry over UDP/TCP port 53.
  if "$DIG" "@$ip" -p "$tls_port" "$hostname" "$record_type" \
      +tls "+tls-ca=$CA_FILE" "+tls-hostname=$tls_name" \
      "+time=$TIMEOUT_SECONDS" +tries=1 \
      "$@" > "$output" 2>&1; then
    status=0
  else
    status=$?
  fi
  [ "$status" -eq 0 ] || return 1

  # Reject TLS failures even when dig reports success. The server identity
  # marker is checked exactly, including IP, port and transport (TLS).
  if grep -E '^;; (TLS |Connection to |communications error|no servers could be reached|connection timed out|couldn.t get an answer)' "$output" >/dev/null 2>&1; then
    return 1
  fi

  grep -Fx ';; Got answer:' "$output" >/dev/null 2>&1 &&
    grep -Eq '^;; ->>HEADER<<- opcode: QUERY, status: [A-Z][A-Z0-9_]*, id: [0-9]+' "$output" &&
    grep -Eq '^;; flags: qr([[:space:]]|;)' "$output" &&
    grep -Eq 'QUERY: 1, ANSWER: [0-9]+' "$output" &&
    grep -Fx ";; SERVER: $ip#$tls_port($ip) (TLS)" "$output" >/dev/null 2>&1 || return 1

  return 0
}

# On-demand DNSSEC diagnostics are observational. A separate opt-in scheduled
# evidence collector below may reuse the evaluator; neither path authorizes a
# WAN write or alters the existing DNS health/failover thresholds.
# Inspect the verified dig reply rather than the process exit code alone.
_DNSSECResponseStatus_() {
  sed -n 's/^;; ->>HEADER<<- opcode: QUERY, status: \([A-Z][A-Z0-9_]*\), id: [0-9][0-9]*.*/\1/p' "$1" | head -n 1
}

_DNSSECResponseHasFlag_() {
  awk -v flag="$2" '
    /^;; flags: / {
      for (i=3; i<=NF; i++) {
        f=$i; sub(/;.*/, "", f)
        if (f==flag) found=1
      }
    }
    END {exit !found}
  ' "$1"
}

_DNSSECResponseHasA_() {
  awk '
    /^;; ANSWER SECTION:$/ {in_answer=1; next}
    /^;; / {in_answer=0; next}
    /^;/ {next}
    in_answer && NF>=5 && $2 ~ /^[0-9]+$/ && $3=="IN" && $4=="A" {found=1}
    END {exit !found}
  ' "$1"
}

# Shared per-query evaluator for SSH and WebUI read-only DNSSEC diagnostics.
# Classification is deliberately narrow: only observable violations of an
# expected DNSSEC property count as FAIL. An unexpected DNS rcode, missing A
# record, malformed reply or TLS error cannot prove failed DNSSEC validation.
# Results are returned in shell-local variables, never in policy/failover state.
_EvaluateDNSSECProbe_() {
  local id label file hostname mode response
  id="$1"; label="$2"; file="$3"
  RG_DNSSEC_RESULT=INCONCLUSIVE
  RG_DNSSEC_OBSERVED=TLS_QUERY_FAILED
  case "$label" in
    signed) hostname=cloudflare.com; mode=dnssec ;;
    rejected) hostname=dnssec-failed.org; mode=dnssec ;;
    bypass) hostname=dnssec-failed.org; mode=dnssec-cd ;;
    *) return 2 ;;
  esac
  if ! _RunAuthenticatedDoTQuery_ "$id" "$hostname" A "$file" "$mode"; then
    return 0
  fi
  response="$(_DNSSECResponseStatus_ "$file")"
  RG_DNSSEC_OBSERVED="${response:-MALFORMED_RESPONSE}"
  [ -n "$response" ] || return 0
  case "$label" in
    signed)
      if [ "$response" = NOERROR ]; then
        if ! _DNSSECResponseHasA_ "$file"; then
          RG_DNSSEC_OBSERVED=NOERROR_NO_A
        elif _DNSSECResponseHasFlag_ "$file" cd; then
          # An unexpected CD bit makes the AD interpretation ambiguous.
          RG_DNSSEC_OBSERVED=NOERROR_UNEXPECTED_CD
        elif _DNSSECResponseHasFlag_ "$file" ad; then
          RG_DNSSEC_RESULT=PASS
        else
          # The resolver delivered the signed answer without asserting AD.
          RG_DNSSEC_RESULT=FAIL
          RG_DNSSEC_OBSERVED=NOERROR_WITHOUT_AD
        fi
      else
        RG_DNSSEC_OBSERVED="${response}_UNEXPECTED"
      fi
      ;;
    rejected)
      if [ "$response" = SERVFAIL ] &&
         ! _DNSSECResponseHasFlag_ "$file" ad &&
         ! _DNSSECResponseHasFlag_ "$file" cd; then
        # An intentionally bogus signature MUST be rejected without CD.
        RG_DNSSEC_RESULT=PASS
      elif [ "$response" = NOERROR ] &&
           _DNSSECResponseHasA_ "$file" &&
           ! _DNSSECResponseHasFlag_ "$file" cd; then
        # A bogus signed A record was actually returned without a CD request.
        RG_DNSSEC_RESULT=FAIL
        RG_DNSSEC_OBSERVED=NOERROR_BOGUS_A
      elif [ "$response" = NOERROR ]; then
        RG_DNSSEC_OBSERVED=NOERROR_NO_VERIFIABLE_BOGUS_A
      else
        RG_DNSSEC_OBSERVED="${response}_UNEXPECTED"
      fi
      ;;
    bypass)
      if [ "$response" = NOERROR ] &&
         _DNSSECResponseHasFlag_ "$file" cd &&
         _DNSSECResponseHasA_ "$file"; then
        RG_DNSSEC_RESULT=PASS
      elif [ "$response" = NOERROR ]; then
        # CD flag stripped, empty answer, policy filtering or transient DNS:
        # none alone establishes that DNSSEC validation failed.
        RG_DNSSEC_OBSERVED=NOERROR_CD_BYPASS_UNVERIFIED
      else
        RG_DNSSEC_OBSERVED="${response}_CD_BYPASS_UNVERIFIED"
      fi
      ;;
  esac
  return 0
}

# One-time, read-only, direct authenticated DoT diagnostics. The deliberate
# SERVFAIL is a PASS. Both CLI and WebUI share the same comparison logic.
_RunDNSSECDiagnostics_() (
  local selected attempt id ip tls port extra file label pass fail inconclusive title
  selected="${1:-all}"
  [ "$selected" = all ] || _IsValidID_ "$selected" || {
    _Fail_ 'Usage: dnssec [all|provider-id]'; return 2;
  }
  _RequireProbeDependencies_ || return 2
  RG_INSPECT_CONFIG_HELD=0
  RG_INSPECT_DIR=''
  trap '_CleanupInspectorSession_' EXIT HUP INT TERM
  attempt=0
  until _AcquireConfigLock_; do
    attempt=$((attempt+1))
    [ "$attempt" -lt 6 ] || { _Fail_ 'Configuration busy; DNSSEC diagnostics deferred'; return 2; }
    sleep 1
  done
  RG_INSPECT_CONFIG_HELD=1
  [ ! -L "$RUNTIME/inspectors" ] || { _Fail_ 'Unsafe inspector directory'; return 2; }
  mkdir -p "$RUNTIME/inspectors" || return 2
  RG_INSPECT_DIR="$RUNTIME/inspectors/$$"
  [ ! -e "$RG_INSPECT_DIR" ] && [ ! -L "$RG_INSPECT_DIR" ] && mkdir "$RG_INSPECT_DIR" || {
    _Fail_ 'Unable to reserve DNSSEC diagnostic session'; return 2;
  }
  PROVIDERS="$RG_INSPECT_DIR/providers.tsv"
  _PrepareProviders_ || return 2
  if ! _ReleaseConfigLock_; then
    _Fail_ 'Could not release DNSSEC diagnostic admission lock'; return 2
  fi
  RG_INSPECT_CONFIG_HELD=0
  if [ "$selected" != all ]; then
    _GetProviderInfo_ "$selected" >/dev/null || {
      _Fail_ "Unknown configured provider: $selected"; return 2;
    }
  fi
  _Say_ ''
  _Say_ 'DNSSEC Validation Diagnostics (READ ONLY)'
  _Say_ 'Signed: cloudflare.com / Broken: dnssec-failed.org'
  _Say_ 'The deliberate SERVFAIL is expected, not a resolver health failure.'
  _Say_ 'No changes to WAN DNS, scheduled health checks, or failover counters.'
  pass=0; fail=0; inconclusive=0
  while IFS='|' read -r id ip tls port extra; do
    [ -n "$id" ] || continue
    if [ "$selected" != all ] && [ "$id" != "$selected" ]; then continue; fi
    printf '\nResolver: %s (%s:%s; TLS %s)\n' "$id" "$ip" "$port" "$tls"
    for label in signed rejected bypass; do
      file="$RG_INSPECT_DIR/$label.txt"
      _EvaluateDNSSECProbe_ "$id" "$label" "$file" || return 2
      case "$label" in
        signed) title='Signed domain (NOERROR + AD + A)' ;;
        rejected) title='Broken signature (SERVFAIL)' ;;
        bypass) title='Checking disabled (NOERROR + CD + A)' ;;
      esac
      case "$RG_DNSSEC_RESULT" in
        PASS) _Say_ "  $title: PASS"; pass=$((pass+1)) ;;
        FAIL) _Say_ "  $title: FAIL (observed ${RG_DNSSEC_OBSERVED})"; fail=$((fail+1)) ;;
        INCONCLUSIVE) _Say_ "  $title: INCONCLUSIVE (observed ${RG_DNSSEC_OBSERVED})"; inconclusive=$((inconclusive+1)) ;;
      esac
    done
  done < "$PROVIDERS"
  printf '\nDNSSEC diagnostics: %s PASS, %s FAIL, %s INCONCLUSIVE\n' "$pass" "$fail" "$inconclusive"
  _Say_ 'Observational only; these results do not affect automatic failover.'
  if [ "$fail" -gt 0 ]; then return 1; fi
  if [ "$inconclusive" -gt 0 ] || [ "$pass" -eq 0 ]; then return 2; fi
  return 0
)

# DNSSEC policy evidence phase 1: optional scheduled MONITORING ONLY.
# This runs from the *existing* every-minute health-check cron, at most once
# per 15 minutes, and never invokes switching, NVRAM, Stubby, policy approval,
# health counters or a second cron entry. Default is OFF for all installations.
# Evidence is scoped to policy fingerprint + exact WAN DNS list + endpoint
# identity; a pair of failed observations is only a shadow candidate, NOT a
# verified switching plan. Real failover will require separate release gates.
_DNSSECMonitorCleanup_() {
  if [ "${RG_DSM_CONFIG_HELD:-0}" = 1 ]; then
    _ReleaseConfigLock_ >/dev/null 2>&1 || :
  fi
  if [ "${RG_DSM_RUN_HELD:-0}" = 1 ]; then
    _ReleaseNamedLock_ "$RUNTIME/dnssec-monitor-lock" >/dev/null 2>&1 || :
  fi
  if [ -n "${RG_DSM_WORK:-}" ]; then
    rm -rf "$RG_DSM_WORK"
  fi
}

_DNSSECMonitorPolicyStatus_() {
  if [ -L "$DNSSEC_MONITOR_MARKER" ]; then
    _Say_ 'DNSSEC scheduled monitoring: BLOCKED (unsafe marker)'
    return 2
  fi
  if [ -f "$DNSSEC_MONITOR_MARKER" ]; then
    [ "$(cat "$DNSSEC_MONITOR_MARKER" 2>/dev/null)" = 'monitor-only-v1' ] || {
      _Say_ 'DNSSEC scheduled monitoring: BLOCKED (invalid marker)'; return 2;
    }
    if [ -f "$SCHEDULE_MARKER" ] && [ ! -L "$SCHEDULE_MARKER" ]; then
      _Say_ "DNSSEC scheduled monitoring: ON (read-only, every $((DNSSEC_MONITOR_INTERVAL / 60)) minutes)"
    else
      _Say_ 'DNSSEC scheduled monitoring: PAUSED (ordinary scheduler disabled)'
    fi
    _Say_ 'DNSSEC-driven WAN switching: DISABLED (no approval control implemented)'
    if [ -f "$DNSSEC_MONITOR_DATA" ] && [ ! -L "$DNSSEC_MONITOR_DATA" ]; then
      cat "$DNSSEC_MONITOR_DATA"
    fi
  elif [ -e "$DNSSEC_MONITOR_MARKER" ]; then
    _Say_ 'DNSSEC scheduled monitoring: BLOCKED (invalid marker type)'
    return 2
  else
    _Say_ 'DNSSEC scheduled monitoring: OFF (default)'
  fi
}

_DNSSECMonitorToggle_() {
  local mode staged
  mode="$1"
  [ -d "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ] || {
    _Fail_ 'Unsafe DNSSEC monitor state directory'; return 1;
  }
  if [ -e "$DNSSEC_MONITOR_MARKER" ] || [ -L "$DNSSEC_MONITOR_MARKER" ]; then
    [ -f "$DNSSEC_MONITOR_MARKER" ] && [ ! -L "$DNSSEC_MONITOR_MARKER" ] &&
      [ "$(cat "$DNSSEC_MONITOR_MARKER" 2>/dev/null)" = monitor-only-v1 ] || {
      _Fail_ 'Unsafe or unknown DNSSEC monitor marker; refusing alteration'; return 1;
    }
  fi
  case "$mode" in
    enable)
      [ -f "$SCHEDULE_MARKER" ] && [ ! -L "$SCHEDULE_MARKER" ] || {
        _Fail_ 'Enable ordinary scheduled monitoring first'; return 1;
      }
      _RequireProbeDependencies_ || return 1
      [ -f "$DNSSEC_MONITOR_MARKER" ] && return 0
      staged="$DNSSEC_MONITOR_MARKER.new.$$"
      [ ! -e "$staged" ] && [ ! -L "$staged" ] || return 1
      (umask 077; printf '%s\n' monitor-only-v1 > "$staged") || return 1
      mv "$staged" "$DNSSEC_MONITOR_MARKER" || { rm -f "$staged"; return 1; }
      _Say_ 'DNSSEC scheduled MONITORING ONLY enabled; DNSSEC-triggered switching remains disabled.' ;;
    disable)
      if [ -f "$DNSSEC_MONITOR_MARKER" ]; then
        rm -f "$DNSSEC_MONITOR_MARKER" || return 1
      fi
      _Say_ 'DNSSEC scheduled monitoring disabled; standard DNS monitoring unchanged.' ;;
    *) return 2 ;;
  esac
}

# Status is conservative: any INCONCLUSIVE probe disqualifies the endpoint
# from being a verified DNSSEC failure. No candidate can be inferred from one
# run or from different policy, WAN set, or TLS endpoint identities.
_DNSSECMonitorCombine_() {
  awk -F'|' '
    NF!=3 || ($3!="PASS" && $3!="FAIL" && $3!="INCONCLUSIVE") {bad=1; next}
    {k=$1; if (k !~ /^[a-zA-Z][a-zA-Z0-9_-]*$/ || seen[k "|" $2]++) bad=1;
      if ($2!="signed" && $2!="rejected" && $2!="bypass") bad=1;
      if ($3=="PASS") p[k]++; if ($3=="FAIL") f[k]++; if ($3=="INCONCLUSIVE") u[k]++;
      ids[k]=1; n[k]++; probe[k "|" $2]=$3}
    END {
      if (bad) exit 1
      for (k in ids) {
        if (n[k]!=3) exit 1
        state=(u[k]>0 ? "INCONCLUSIVE" : f[k]>0 ? "FAIL" : p[k]==3 ? "PASS" : "INCONCLUSIVE")
        print k "|" state "|" probe[k "|signed"] "|" probe[k "|rejected"] "|" probe[k "|bypass"]
      }
    }' "$1"
}

_RunScheduledDNSSECMonitor_() (
  umask 077
  local mode now previous_epoch epoch wan_snapshot scope provider_file results combined id ip tls port extra
  local label file outcome overall state shadow prior_line prior_scope prior_time prior_state
  local stage last_stage data_file previous_data previous_delta detail
  mode="${1:-auto}"
  [ "$mode" = auto ] || [ "$mode" = manual ] || return 2
  if [ -e "$DNSSEC_MONITOR_MARKER" ] || [ -L "$DNSSEC_MONITOR_MARKER" ]; then
    [ -f "$DNSSEC_MONITOR_MARKER" ] && [ ! -L "$DNSSEC_MONITOR_MARKER" ] &&
      [ "$(cat "$DNSSEC_MONITOR_MARKER" 2>/dev/null)" = monitor-only-v1 ] || {
      _Fail_ 'DNSSEC MONITOR: unsafe or invalid opt-in marker'; return 1;
    }
  else
    return 0
  fi
  [ -f "$SCHEDULE_MARKER" ] && [ ! -L "$SCHEDULE_MARKER" ] || return 0
  [ -d "$RUNTIME" ] && [ ! -L "$RUNTIME" ] || {
    _Fail_ 'DNSSEC MONITOR: unsafe runtime directory'; return 1;
  }
  RG_DSM_RUN_HELD=0; RG_DSM_CONFIG_HELD=0; RG_DSM_WORK=''
  trap '_DNSSECMonitorCleanup_' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if ! _AcquireNamedLock_ "$RUNTIME/dnssec-monitor-lock"; then
    _Say_ 'DNSSEC MONITOR: another observer active; skipped'; return 0
  fi
  RG_DSM_RUN_HELD=1
  for data_path in "$DNSSEC_MONITOR_DATA" "$RUNTIME/dnssec-monitor-last"; do
    if [ -e "$data_path" ] || [ -L "$data_path" ]; then
      [ -f "$data_path" ] && [ ! -L "$data_path" ] || {
        _Fail_ 'DNSSEC MONITOR: unsafe runtime output'; return 1;
      }
    fi
  done
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
    [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ] || {
      _Say_ 'DNSSEC MONITOR: recovery hold/transaction; no observation'; return 0;
    }
  _MaintenancePriorityPending_ && {
    _Say_ 'DNSSEC MONITOR: maintenance priority; skipped'; return 0;
  }
  now="$(date -u +%s 2>/dev/null)" || return 1
  case "$now" in ''|*[!0-9]*) return 1 ;; esac
  [ ! -L "$DNSSEC_MONITOR_DATA" ] && [ ! -L "$RUNTIME/dnssec-monitor-last" ] || {
    _Fail_ 'Unsafe DNSSEC monitor output'; return 1;
  }
  if [ "$mode" = auto ] && [ -f "$RUNTIME/dnssec-monitor-last" ]; then
    previous_epoch="$(cat "$RUNTIME/dnssec-monitor-last" 2>/dev/null)" || return 1
    case "$previous_epoch" in ''|*[!0-9]*) _Fail_ 'Invalid DNSSEC monitor timestamp'; return 1 ;; esac
    [ "${#previous_epoch}" -le 12 ] || { _Fail_ 'Invalid DNSSEC monitor timestamp length'; return 1; }
    if [ "$now" -ge "$previous_epoch" ] &&
       [ $((now - previous_epoch)) -lt "$DNSSEC_MONITOR_INTERVAL" ]; then
      return 0
    fi
  fi
  _RequireProbeDependencies_ || return 1
  RG_DSM_WORK="$RUNTIME/dnssec-monitor-$$"
  [ ! -e "$RG_DSM_WORK" ] && [ ! -L "$RG_DSM_WORK" ] || return 1
  mkdir "$RG_DSM_WORK" || return 1
  if ! _AcquireConfigLock_; then
    _Say_ 'DNSSEC MONITOR: configuration busy; skipped'; return 0
  fi
  RG_DSM_CONFIG_HELD=1
  PROVIDERS="$RG_DSM_WORK/providers.tsv"
  _PrepareProviders_ || return 1
  epoch="$(_GetMonitorPolicyEpoch_)" || return 1
  wan_snapshot="$(_ReadWANRulelist_)" || return 1
  # Include the full authenticated endpoint inventory in the scope.
  scope="$( { printf '%s\n' "$epoch" "$wan_snapshot"; cat "$PROVIDERS"; } | _SHA256Digest_ )" || return 1
  case "$scope" in ''|*[!0-9a-f]*) return 1 ;; esac
  [ "${#scope}" -eq 64 ] || return 1
  _ReleaseConfigLock_ || return 1
  RG_DSM_CONFIG_HELD=0
  results="$RG_DSM_WORK/probes.tsv"
  : > "$results" || return 1
  while IFS='|' read -r id ip tls port extra; do
    [ -n "$id" ] || continue
    for label in signed rejected bypass; do
      file="$RG_DSM_WORK/$id-$label.txt"
      _EvaluateDNSSECProbe_ "$id" "$label" "$file" || return 1
      printf '%s|%s|%s\n' "$id" "$label" "$RG_DNSSEC_RESULT" >> "$results" || return 1
    done
  done < "$PROVIDERS"
  combined="$RG_DSM_WORK/combined.tsv"
  _DNSSECMonitorCombine_ "$results" > "$combined" || return 1
  [ -s "$combined" ] || return 1
  # Discard any stale results if configuration, live WAN, or enrollment was
  # changed during the DNSSEC cycle. Absolutely no WAN operations follow.
  if ! _AcquireConfigLock_; then
    _Say_ 'DNSSEC MONITOR: config changed or busy; discarding evidence'; return 0
  fi
  RG_DSM_CONFIG_HELD=1
  [ "$(_GetMonitorPolicyEpoch_)" = "$epoch" ] &&
    [ "$(_ReadWANRulelist_)" = "$wan_snapshot" ] || {
    _Say_ 'DNSSEC MONITOR: policy/WAN changed; discarding evidence'; return 0;
  }
  _ReleaseConfigLock_ || return 1
  RG_DSM_CONFIG_HELD=0
  [ -f "$DNSSEC_MONITOR_MARKER" ] && [ ! -L "$DNSSEC_MONITOR_MARKER" ] &&
    [ "$(cat "$DNSSEC_MONITOR_MARKER" 2>/dev/null)" = monitor-only-v1 ] || {
    _Say_ 'DNSSEC MONITOR: opt-in revoked during probing; discarding results'; return 0;
  }
  previous_data="$DNSSEC_MONITOR_DATA"
  prior_scope=''; prior_time=0
  if [ -f "$previous_data" ] && [ ! -L "$previous_data" ]; then
    prior_scope="$(sed -n '1s/^#scope=//p' "$previous_data")"
    prior_time="$(sed -n '2s/^#observed_at=//p' "$previous_data")"
  fi
  case "$prior_time" in ''|*[!0-9]*) prior_time=0 ;; esac
  [ "${#prior_time}" -le 12 ] || prior_time=0
  previous_delta=$((now - prior_time))
  data_file="$RG_DSM_WORK/report.tsv"
  printf '#scope=%s\n#observed_at=%s\n#mode=monitor-only; automatic DNSSEC switching DISABLED\n' "$scope" "$now" > "$data_file" || return 1
  while IFS='|' read -r id ip tls port extra; do
    [ -n "$id" ] || continue
    detail="$(awk -F'|' -v id="$id" '$1==id {print; exit}' "$combined")"
    state="$(printf '%s\n' "$detail" | awk -F'|' '{print $2}')"
    [ -n "$state" ] || return 1
    shadow=NONE
    if [ "$state" = FAIL ]; then
      shadow=UNCONFIRMED
      if [ "$prior_scope" = "$scope" ] && [ "$previous_delta" -ge 60 ] &&
         [ "$previous_delta" -le 3600 ]; then
        prior_line="$(awk -F'|' -v id="$id" '$1==id {print $1"|"$2"|"$3"|"$4"|"$5"|"$6; exit}' "$previous_data")"
        prior_state="$(printf '%s\n' "$prior_line" | awk -F'|' '{print $5}')"
        if [ "$prior_line" = "$id|$ip|$tls|$port|FAIL|UNCONFIRMED" ] ||
           [ "$prior_line" = "$id|$ip|$tls|$port|FAIL|CONFIRMED" ]; then
          [ "$prior_state" = FAIL ] && shadow=CONFIRMED
        fi
      fi
    fi
    # Columns: id|IP|TLS-name|port|overall|shadow|signed|rejected|bypass.
    printf '%s|%s|%s|%s|%s|%s|%s\n' "$id" "$ip" "$tls" "$port" "$state" "$shadow" "${detail#*|*|}" >> "$data_file" || return 1
    _Say_ "DNSSEC MONITOR: $id $state (shadow=$shadow; no WAN switching)"
  done < "$PROVIDERS"
  [ ! -L "$DNSSEC_MONITOR_DATA" ] && [ ! -L "$RUNTIME/dnssec-monitor-last" ] || return 1
  stage="$DNSSEC_MONITOR_DATA.new.$$"; last_stage="$RUNTIME/dnssec-monitor-last.new.$$"
  [ ! -e "$stage" ] && [ ! -L "$stage" ] &&
    [ ! -e "$last_stage" ] && [ ! -L "$last_stage" ] || return 1
  cp "$data_file" "$stage" && printf '%s\n' "$now" > "$last_stage" &&
    mv "$stage" "$DNSSEC_MONITOR_DATA" && mv "$last_stage" "$RUNTIME/dnssec-monitor-last" || {
      rm -f "$stage" "$last_stage"; return 1;
    }
  _Say_ 'DNSSEC MONITOR: completed (read-only evidence; no DNSSEC-triggered WAN writes)'
  return 0
)

_ManageDNSSECMonitor_() {
  case "${1:-status}" in
    status) _DNSSECMonitorPolicyStatus_ ;;
    enable|disable) _DNSSECMonitorToggle_ "$1" ;;
    run) _RunScheduledDNSSECMonitor_ manual ;;
    *) _Fail_ 'Usage: dnssec-monitor [status|enable|disable|run]'; return 2 ;;
  esac
}

# DNSSEC policy evidence phase 2: an ON-DEMAND, READ-ONLY pool planner.
# This never grants DNSSEC WAN-switch authority. It must not call the WAN
# switching, policy approval, cron, service, or persistent state mutators.
# Planning requires confirmed current-member failures and an independently
# healthy backup; all other states fail closed with a descriptive HOLD.
_DNSSECPlanCleanup_() {
  if [ "${RG_DSP_CONFIG_HELD:-0}" = 1 ]; then
    _ReleaseConfigLock_ >/dev/null 2>&1 || :
  fi
  if [ "${RG_DSP_LOCK_HELD:-0}" = 1 ]; then
    _ReleaseNamedLock_ "$RUNTIME/dnssec-plan-lock" >/dev/null 2>&1 || :
  fi
  if [ -n "${RG_DSP_WORK:-}" ] && [ -d "$RG_DSP_WORK" ] &&
     [ ! -L "$RG_DSP_WORK" ]; then
    rm -rf "$RG_DSP_WORK"
  fi
}

# Validate the COMPLETE evidence file, not selected convenient lines. Provider
# ID order and every identity must match; active WAN must equal its enrolled
# preferred identities, including IPv6 addresses and non-default TLS ports.
# Fields: active-count|confirmed-failures|unconfirmed-failures|passes|unknowns
_DNSSECPlanValidateEvidence_() {
  local evidence providers live scope now
  evidence="$1"; providers="$2"; live="$3"; scope="$4"; now="$5"
  awk -F'|' -v scope="$scope" -v now="$now" '
    FILENAME==ARGV[1] {
      if (NF!=4 || $1 !~ /^[a-zA-Z][a-zA-Z0-9_-]*$/ || ids[$1]++) bad=1
      provider[++n]=$1; ip[$1]=$2; tls[$1]=$3; port[$1]=$4
      if ($1 ~ /^wan[0-9]+$/) {
        k=$1; sub(/^wan/,"",k)
        if (k+0!=++wan) bad=1
      }
      next
    }
    FILENAME==ARGV[2] {
      if (NF!=5 || ++l>wan) bad=1
      id="wan" l
      if (tolower($1)!=tolower(ip[id]) || $2!=port[id] ||
          tolower($3)!=tolower(tls[id])) bad=1
      next
    }
    FILENAME==ARGV[3] {
      if (FNR==1) {if ($0!="#scope=" scope) bad=1; next}
      if (FNR==2) {
        if ($0 !~ /^#observed_at=[0-9]+$/) bad=1
        t=$0; sub(/^#observed_at=/,"",t)
        if (length(t)>12 || t+0>now || now-t>1800 || now-t<0) bad=1
        next
      }
      if (FNR==3) {
        if ($0!="#mode=monitor-only; automatic DNSSEC switching DISABLED") bad=1
        next
      }
      r++
      if (FNR!=r+3 || NF!=9 || $1!=provider[r] ||
          $2!=ip[$1] || $3!=tls[$1] || $4!=port[$1] ||
          ($5!="PASS" && $5!="FAIL" && $5!="INCONCLUSIVE")) bad=1
      if ($7!="PASS" && $7!="FAIL" && $7!="INCONCLUSIVE") bad=1
      if ($8!="PASS" && $8!="FAIL" && $8!="INCONCLUSIVE") bad=1
      if ($9!="PASS" && $9!="FAIL" && $9!="INCONCLUSIVE") bad=1
      f=($7=="FAIL" || $8=="FAIL" || $9=="FAIL")
      u=($7=="INCONCLUSIVE" || $8=="INCONCLUSIVE" || $9=="INCONCLUSIVE")
      expected=(u ? "INCONCLUSIVE" : f ? "FAIL" : "PASS")
      if ($5!=expected) bad=1
      if (($5=="PASS" || $5=="INCONCLUSIVE") && $6!="NONE") bad=1
      if ($5=="FAIL" && $6!="CONFIRMED" && $6!="UNCONFIRMED") bad=1
      if ($1 ~ /^wan[0-9]+$/) {
        if ($5=="PASS") passes++
        else if ($5=="INCONCLUSIVE") unknowns++
        else if ($6=="CONFIRMED") confirmed++
        else unconfirmed++
      }
      next
    }
    END {
      if (bad || !wan || l!=wan || r!=n) exit 1
      printf "%s|%s|%s|%s|%s\n",wan,confirmed+0,unconfirmed+0,passes+0,unknowns+0
    }
  ' "$providers" "$live" "$evidence"
}

_DNSSECPlanGate_() {
  [ -f "$DNSSEC_MONITOR_MARKER" ] && [ ! -L "$DNSSEC_MONITOR_MARKER" ] &&
    [ "$(cat "$DNSSEC_MONITOR_MARKER" 2>/dev/null)" = monitor-only-v1 ] &&
    [ -f "$SCHEDULE_MARKER" ] && [ ! -L "$SCHEDULE_MARKER" ] || {
    _Say_ 'DNSSEC PLAN: HOLD_MONITOR_OFF (observer and ordinary scheduler must be enabled)'; return 1;
  }
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
    [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ] &&
    [ ! -e "$PREFERRED_SYNC" ] && [ ! -L "$PREFERRED_SYNC" ] || {
    _Say_ 'DNSSEC PLAN: HOLD_RECOVERY_STATE'; return 1;
  }
  if _RecursiveUnboundProduction_; then
    _Say_ 'DNSSEC PLAN: HOLD_RECURSIVE_UNBOUND (monitoring only)'; return 1
  fi
  if ! _CheckAutomaticFailoverAuthorization_ >/dev/null 2>&1; then
    _Say_ 'DNSSEC PLAN: HOLD_POLICY_OR_FAILOVER_AUTHORIZATION'; return 1
  fi
  if _MaintenancePriorityPending_; then
    _Say_ 'DNSSEC PLAN: HOLD_MAINTENANCE'; return 1
  fi
  return 0
}

_RunDNSSECPoolPlanner_() (
  umask 077
  local now epoch scope wan_snapshot snapshot_hash snapshot_new scope_new
  local metrics total confirmed unconfirmed healthy unknown current id ip tls port extra
  local candidate backups members label response good backup_count active_state
  RG_DSP_CONFIG_HELD=0; RG_DSP_LOCK_HELD=0; RG_DSP_WORK=''
  trap '_DNSSECPlanCleanup_' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  _Say_ 'DNSSEC Pool Planner (DRY RUN; NO WAN SWITCHING)'
  [ -d "$RUNTIME" ] && [ ! -L "$RUNTIME" ] || {
    _Say_ 'DNSSEC PLAN: HOLD_UNSAFE_RUNTIME'; return 0;
  }
  if ! _AcquireNamedLock_ "$RUNTIME/dnssec-plan-lock"; then
    _Say_ 'DNSSEC PLAN: HOLD_CONCURRENT_PLANNER'; return 0
  fi
  RG_DSP_LOCK_HELD=1
  _DNSSECPlanGate_ || return 0
  [ -f "$DNSSEC_MONITOR_DATA" ] && [ ! -L "$DNSSEC_MONITOR_DATA" ] || {
    _Say_ 'DNSSEC PLAN: HOLD_NO_SAFE_EVIDENCE'; return 0;
  }
  [ -f "$PREF_RULELIST" ] && [ ! -L "$PREF_RULELIST" ] &&
    [ -f "$PREF_PROVIDERS" ] && [ ! -L "$PREF_PROVIDERS" ] || {
    _Say_ 'DNSSEC PLAN: HOLD_UNSAFE_PREFERRED_SNAPSHOT'; return 0;
  }
  if ! _AcquireConfigLock_; then
    _Say_ 'DNSSEC PLAN: HOLD_CONFIG_BUSY'; return 0
  fi
  RG_DSP_CONFIG_HELD=1
  RG_DSP_WORK="$RUNTIME/dnssec-plan-$$"
  [ ! -e "$RG_DSP_WORK" ] && [ ! -L "$RG_DSP_WORK" ] &&
    mkdir "$RG_DSP_WORK" || {
    _Say_ 'DNSSEC PLAN: HOLD_UNSAFE_TEMP_PATH'; return 0;
  }
  PROVIDERS="$RG_DSP_WORK/providers.tsv"
  POOLS="$RG_DSP_WORK/pools.tsv"
  _ValidatePreferredSnapshot_ >/dev/null 2>&1 &&
    _PrepareProviders_ >/dev/null 2>&1 &&
    _PrepareResolverPools_ >/dev/null 2>&1 || {
    _Say_ 'DNSSEC PLAN: HOLD_INVALID_ENROLLMENT'; return 0;
  }
  current="$(_GetActiveWANPool_ 2>/dev/null || :)"
  if [ "$current" != preferred ]; then
    _Say_ 'DNSSEC PLAN: HOLD_NOT_ON_PREFERRED (this planner does not plan failback)'; return 0
  fi
  wan_snapshot="$(_ReadWANRulelist_)" || return 0
  printf '%s\n' "$wan_snapshot" | _ParseDNSRulelist_ > "$RG_DSP_WORK/live.tsv" || {
    _Say_ 'DNSSEC PLAN: HOLD_INVALID_LIVE_WAN'; return 0;
  }
  epoch="$(_GetMonitorPolicyEpoch_)" || {
    _Say_ 'DNSSEC PLAN: HOLD_POLICY_EPOCH_UNAVAILABLE'; return 0;
  }
  scope="$( { printf '%s\n' "$epoch" "$wan_snapshot"; cat "$PROVIDERS"; } | _SHA256Digest_ )" || return 0
  now="$(date -u +%s 2>/dev/null)" || return 0
  case "$now:$scope" in *[!0-9a-f:]*|'') _Say_ 'DNSSEC PLAN: HOLD_INVALID_SCOPE_OR_TIME'; return 0 ;; esac
  [ "${#scope}" -eq 64 ] || return 0
  cp "$DNSSEC_MONITOR_DATA" "$RG_DSP_WORK/evidence.tsv" || return 0
  snapshot_hash="$(_SHA256Digest_ "$RG_DSP_WORK/evidence.tsv")" || return 0
  metrics="$(_DNSSECPlanValidateEvidence_ "$RG_DSP_WORK/evidence.tsv" "$PROVIDERS" "$RG_DSP_WORK/live.tsv" "$scope" "$now")" || {
    _Say_ 'DNSSEC PLAN: HOLD_STALE_OR_INVALID_EVIDENCE'; return 0;
  }
  IFS='|' read -r total confirmed unconfirmed healthy unknown <<EOF_RG_PLAN_METRICS
$metrics
EOF_RG_PLAN_METRICS
  _ReleaseConfigLock_ || return 0
  RG_DSP_CONFIG_HELD=0
  _Say_ "DNSSEC PLAN: active=$total confirmed=$confirmed unconfirmed=$unconfirmed pass=$healthy inconclusive=$unknown"
  if [ "$confirmed" -eq 0 ]; then
    _Say_ 'DNSSEC PLAN: NO_CONFIRMED_ACTIVE_FAILURE'; return 0
  fi
  if [ "$unknown" -gt 0 ] || [ "$unconfirmed" -gt 0 ]; then
    _Say_ 'DNSSEC PLAN: HOLD_MIXED_OR_UNCONFIRMED'; return 0
  fi
  if [ "$healthy" -gt 0 ]; then
    _Say_ 'DNSSEC PLAN: HOLD_HEALTHY_ACTIVE_SURVIVORS (no pool-wide switch)'; return 0
  fi
  _RequireProbeDependencies_ || { _Say_ 'DNSSEC PLAN: HOLD_PROBE_DEPENDENCIES'; return 0; }
  # Re-confirm ALL affected live preferred endpoints now. Historical shadow
  # evidence alone must never create even a positive dry-run recommendation.
  # Any recovered or indeterminate current member vetoes pool-wide selection.
  while IFS='|' read -r id ip tls port extra; do
    case "$id" in wan[0-9]*) : ;; *) continue ;; esac
    active_state=PASS
    for label in signed rejected bypass; do
      response="$RG_DSP_WORK/active-$id-$label.txt"
      _EvaluateDNSSECProbe_ "$id" "$label" "$response" || {
        active_state=INCONCLUSIVE; break;
      }
      case "$RG_DNSSEC_RESULT" in
        INCONCLUSIVE) active_state=INCONCLUSIVE ;;
        FAIL) [ "$active_state" = INCONCLUSIVE ] || active_state=FAIL ;;
        PASS) : ;;
        *) active_state=INCONCLUSIVE ;;
      esac
    done
    if [ "$active_state" != FAIL ]; then
      _Say_ "DNSSEC PLAN: HOLD_ACTIVE_RECHECK_${active_state} ($id; no pool-wide switch)"
      return 0
    fi
  done < "$PROVIDERS"
  backup_count=0
  # Backup pools only; do not propose a wanpool made entirely of the
  # DNSSEC-failing enrolled WAN endpoints.
  backups="$RG_DSP_WORK/backups.tsv"
  awk -F'|' '$1 ~ /^backup[0-9]+$/ {print $1}' "$POOLS" > "$backups" || return 0
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    backup_count=$((backup_count+1))
    members="$RG_DSP_WORK/$candidate-members.tsv"
    _GetPoolMembers_ "$candidate" > "$members" || continue
    [ -s "$members" ] || continue
    # Require two full *independent* ordinary-health runs. Any mismatch,
    # transport problem, or no-response disqualifies this alternative.
    if ! _ProbeResolverPool_ "$candidate" >/dev/null 2>&1 ||
       ! _ProbeResolverPool_ "$candidate" >/dev/null 2>&1; then
      _Say_ "DNSSEC PLAN: $candidate rejected (ordinary health did not pass twice)"
      continue
    fi
    good=1
    while IFS='|' read -r id ip tls port extra; do
      [ -n "$id" ] || continue
      for label in signed rejected bypass; do
        response="$RG_DSP_WORK/$candidate-$id-$label.txt"
        _EvaluateDNSSECProbe_ "$id" "$label" "$response" || { good=0; break; }
        [ "$RG_DNSSEC_RESULT" = PASS ] || { good=0; break; }
      done
      [ "$good" -eq 1 ] || break
    done < "$members"
    if [ "$good" -ne 1 ]; then
      _Say_ "DNSSEC PLAN: $candidate rejected (fresh DNSSEC proof not all PASS)"
      continue
    fi
    # Long probe cycles can overlap policy changes, new scheduled evidence,
    # authorization revocation or WAN switches. Re-evaluate all safety gates
    # against the exact initial scope and evidence before reporting a plan.
    if ! _AcquireConfigLock_; then
      _Say_ 'DNSSEC PLAN: HOLD_CONFIG_CHANGED_DURING_PROBE'; return 0
    fi
    RG_DSP_CONFIG_HELD=1
    # The original scope encodes epoch + WAN + inventory; reconstruct it
    # exactly instead of relying on incidental command output formatting.
    epoch="$(_GetMonitorPolicyEpoch_)" || return 0
    [ "$(_ReadWANRulelist_)" = "$wan_snapshot" ] || {
      _Say_ 'DNSSEC PLAN: HOLD_WAN_CHANGED_DURING_PROBE'; return 0;
    }
    scope_new="$( { printf '%s\n' "$epoch" "$wan_snapshot"; cat "$PROVIDERS"; } | _SHA256Digest_ )" || return 0
    [ "$scope_new" = "$scope" ] &&
      [ "$(_SHA256Digest_ "$DNSSEC_MONITOR_DATA" 2>/dev/null)" = "$snapshot_hash" ] &&
      [ "$(_GetActiveWANPool_ 2>/dev/null || :)" = preferred ] &&
      _DNSSECPlanGate_ >/dev/null 2>&1 || {
      _Say_ 'DNSSEC PLAN: HOLD_SCOPE_OR_APPROVAL_CHANGED'; return 0;
    }
    now="$(date -u +%s 2>/dev/null)" || return 0
    _DNSSECPlanValidateEvidence_ "$RG_DSP_WORK/evidence.tsv" "$PROVIDERS" "$RG_DSP_WORK/live.tsv" "$scope" "$now" >/dev/null || {
      _Say_ 'DNSSEC PLAN: HOLD_EVIDENCE_EXPIRED'; return 0;
    }
    _ReleaseConfigLock_ || return 0
    RG_DSP_CONFIG_HELD=0
    _Say_ "DNSSEC PLAN: ADVISORY_SAFE_BACKUP=$candidate (ordinary=PASS+PASS, DNSSEC=ALL_PASS)"
    _Say_ 'DNSSEC PLAN: NO WAN CHANGE. Separate switching authorization is not implemented.'
    return 0
  done < "$backups"
  if [ "$backup_count" -eq 0 ]; then
    _Say_ 'DNSSEC PLAN: HOLD_NO_CONFIGURED_BACKUP'
  else
    _Say_ 'DNSSEC PLAN: HOLD_NO_VERIFIED_SAFE_BACKUP'
  fi
  return 0
)

# Only DNS ANSWER SECTION resource records can satisfy health policies.
# Other sections may contain valid records of the requested type, but they
# are not the answer to the policy query. Keep this independent of the dig
# presentation flags as a fail-closed guard if verbose output is encountered.
_HasDNSAnswerRecord_() {
  local response record_type expected_value
  response="$1"; record_type="$2"; expected_value="$3"

  printf '%s\n' "$response" | awk -v qt="$record_type" -v expected="$expected_value" '
    /^;; ANSWER SECTION:$/ { in_answer=1; next }
    /^;; / { in_answer=0; next }
    /^;/ { next }
    in_answer && NF>=5 && $2 ~ /^[0-9]+$/ && $3 == "IN" && $4 == qt &&
      (expected == "-" || $5 == expected) { found=1; exit }
    END { exit found ? 0 : 1 }
  '
}

# Short configuration commits and actual WAN mutations share the config lock.
# Probe cycles retain the WAN lock for failover serialization, but never hold
# the configuration lock while waiting for DNS or user input.
# Reuse the same conservative stale-owner/reclaim safeguards for both locks.
_AcquireNamedLock_() {
  local lockpath owner previous acquire_guard outcome reclaimed

  lockpath="$1"
  acquire_guard="$lockpath.reclaim"

  # The short-lived reclaim guard serializes competing lock acquisitions.
  if ! mkdir "$acquire_guard" 2>/dev/null; then
    return 1
  fi

  outcome=1
  reclaimed=0

  if mkdir "$lockpath" 2>/dev/null; then
    # A new lock belongs only to this process, not to its parent shell.
    if (umask 077; printf '%s\n' "$$" > "$lockpath/owner"); then
      outcome=0
    else
      rmdir "$lockpath" 2>/dev/null || :
    fi
  elif [ -d "$lockpath" ] && [ ! -L "$lockpath" ] &&
       [ -f "$lockpath/owner" ] && [ ! -L "$lockpath/owner" ]; then
    owner="$(cat "$lockpath/owner" 2>/dev/null || :)"

    case "$owner" in
      ''|*[!0-9]*)
        owner=''
        ;;
    esac

    # Only reclaim an unambiguously dead owner's lock. Never steal a live
    # monitor or WAN writer's lock simply because it is taking too long.
    if [ -n "$owner" ] && [ "$owner" != "$$" ] &&
       [ -d /proc ] && [ ! -e "/proc/$owner" ] &&
       ! kill -0 "$owner" 2>/dev/null; then
      previous="$lockpath.dead.$$"

      if [ ! -e "$previous" ] && [ ! -L "$previous" ] &&
         [ "$(cat "$lockpath/owner" 2>/dev/null || :)" = "$owner" ] &&
         mv "$lockpath" "$previous"; then
        if [ -f "$previous/owner" ] && [ ! -L "$previous/owner" ] &&
           [ "$(cat "$previous/owner" 2>/dev/null || :)" = "$owner" ] &&
           rm -f "$previous/owner" && rmdir "$previous"; then
          if mkdir "$lockpath" 2>/dev/null; then
            if (umask 077; printf '%s\n' "$$" > "$lockpath/owner"); then
              outcome=0
              reclaimed=1
            else
              rmdir "$lockpath" 2>/dev/null || :
            fi
          fi
        else
          _Fail_ "Stale lock needs manual inspection: $previous"
        fi
      fi
    fi
  fi

  if ! rmdir "$acquire_guard" 2>/dev/null; then
    _Fail_ "Lock acquisition guard needs manual inspection: $acquire_guard"
    return 1
  fi

  if [ "$outcome" -ne 0 ]; then
    return 1
  fi

  if [ "$reclaimed" -eq 1 ]; then
    _Say_ 'NOTICE: reclaimed lock held by a terminated ResolvGuard process.'
  fi

  return 0
}

_ReleaseNamedLock_() {
  local lockpath owner
  lockpath="$1"

  if [ ! -d "$lockpath" ] || [ -L "$lockpath" ]; then
    return 1
  fi
  if [ ! -f "$lockpath/owner" ] || [ -L "$lockpath/owner" ]; then
    return 1
  fi

  owner="$(cat "$lockpath/owner")"
  if [ "$owner" != "$$" ]; then
    return 1
  fi

  rm -f "$lockpath/owner" && rmdir "$lockpath"
}

_AcquireWANLock_() { _AcquireNamedLock_ "$WAN_LOCK"; }
_ReleaseWANLock_() { _ReleaseNamedLock_ "$WAN_LOCK"; }
_AcquireConfigLock_() { _AcquireNamedLock_ "$CONFIG_LOCK"; }
_ReleaseConfigLock_() { _ReleaseNamedLock_ "$CONFIG_LOCK"; }

# Interactive maintenance has priority over recurring scheduled monitoring.
# This is an admission gate, not a replacement for the WAN transaction lock:
# never take a live WAN lock away from an active scheduler or writer.
_MaintenancePriorityPending_() {
  if [ -e "$MAINTENANCE_LOCK" ] || [ -L "$MAINTENANCE_LOCK" ]; then
    return 0
  fi

  if [ -e "$MAINTENANCE_LOCK.reclaim" ] || [ -L "$MAINTENANCE_LOCK.reclaim" ]; then
    return 0
  fi

  return 1
}

_AcquireMaintenancePriority_() {
  if ! _AcquireNamedLock_ "$MAINTENANCE_LOCK"; then
    _Fail_ 'Another interactive maintenance operation is pending or active'
    return 1
  fi

  RG_MAINTENANCE_PRIORITY_HELD=1
  return 0
}

_ReleaseMaintenancePriority_() {
  if [ "${RG_MAINTENANCE_PRIORITY_HELD:-0}" != 1 ]; then
    return 0
  fi

  if ! _ReleaseNamedLock_ "$MAINTENANCE_LOCK"; then
    return 1
  fi

  RG_MAINTENANCE_PRIORITY_HELD=0
  return 0
}

# The maintenance reservation is also used for interactive policy actions.
# Keeping one priority gate prevents cron from racing either kind of operation.
# The active WAN lock remains exclusive: this function never steals it.
_AcquireWANLockWithInteractivePriority_() {
  local operation attempt

  operation="$1"

  # Reserve admission before waiting for an existing DNS operation to finish.
  if ! _AcquireMaintenancePriority_; then
    return 1
  fi

  attempt=1
  while [ "$attempt" -le 90 ]; do
    if _AcquireWANLock_; then
      return 0
    fi

    if [ "$attempt" -eq 1 ]; then
      if [ "$operation" = policy ]; then
        _Say_ 'DNS policy administration has priority; waiting for the current WAN operation to finish...'
      else
        _Say_ 'DNS maintenance has priority; waiting for the current WAN operation to finish...'
      fi
    fi

    if [ "$attempt" -eq 90 ]; then
      break
    fi

    sleep 1
    attempt=$((attempt + 1))
  done

  if [ "$operation" = policy ]; then
    _Fail_ 'WAN lock still unavailable; policy administration deferred without stealing a live lock'
  else
    _Fail_ 'WAN lock still unavailable; maintenance aborted without stealing a live lock'
  fi

  _ReleaseMaintenancePriority_ >/dev/null 2>&1 || :
  return 1
}

_AcquireWANLockForMaintenance_() {
  _AcquireWANLockWithInteractivePriority_ maintenance
}

# Called only while holding CONFIG_LOCK by maintenance operations.
# Inspector admission briefly holds CONFIG_LOCK before making its private
# session directory, so uninstall cannot race a new inspector session.
_ActiveInspectorSessions_() {
  local session

  # Recognize both current direct-DoT sessions and pre-upgrade inspectors
  # that may still own a legacy port slot during an upgrade transition.
  for session in "$RUNTIME"/inspectors/* "$RUNTIME"/inspector-slots/slot-*; do
    if [ -e "$session" ] || [ -L "$session" ]; then
      return 0
    fi
  done

  return 1
}

# Inspector cleanup never touches the scheduler WAN lock or production Stubby.
_CleanupInspectorSession_() {
  rm -f "$RUNTIME/inspection-$$.txt"

  if [ -n "${RG_INSPECT_DIR:-}" ]; then
    rm -rf "$RG_INSPECT_DIR"
  fi

  if [ "${RG_INSPECT_CONFIG_HELD:-0}" = 1 ]; then
    _ReleaseConfigLock_ >/dev/null 2>&1 || :
  fi
}

# Read-only lock classification for interactive status. Never reclaim a lock just
# to draw a menu, and never call synchronization from the header.
_GetWANLockDisplay_() {
  local owner
  if [ -e "$WAN_LOCK.reclaim" ] || [ -L "$WAN_LOCK.reclaim" ]; then
    _Say_ 'DNS OPERATION / LOCK IN PROGRESS'
    return 0
  fi
  if [ -e "$WAN_LOCK" ] || [ -L "$WAN_LOCK" ]; then
    if [ -d "$WAN_LOCK" ] && [ ! -L "$WAN_LOCK" ] &&
       [ -f "$WAN_LOCK/owner" ] && [ ! -L "$WAN_LOCK/owner" ]; then
      owner="$(cat "$WAN_LOCK/owner" 2>/dev/null || :)"
      case "$owner" in
        ''|*[!0-9]*) : ;;
        *) if kill -0 "$owner" 2>/dev/null; then
             _Say_ 'DNS OPERATION IN PROGRESS'
             return 0
           fi ;;
      esac
    fi
    _Say_ 'WAN LOCK NEEDS REVIEW'
    return 0
  fi
  return 1
}

# Policy review and revocation take the same interactive admission priority as
# maintenance. New cron cycles skip; a current WAN writer always finishes.
_AcquireWANLockForPolicy_() {
  if ! _AcquireWANLockWithInteractivePriority_ policy; then
    return 1
  fi

  RG_POLICY_WAN_HELD=1
  return 0
}

_ReleasePolicyWANLock_() {
  if [ "${RG_POLICY_WAN_HELD:-0}" != 1 ]; then
    return 0
  fi

  if ! _ReleaseWANLock_; then
    return 1
  fi

  RG_POLICY_WAN_HELD=0
  return 0
}

# Policy review also reads shared configuration. Hold CONFIG_LOCK only during
# its initial snapshot and final approval commit, never during user input.
_AcquireConfigLockForPolicy_() {
  local attempt

  attempt=1
  while [ "$attempt" -le 12 ]; do
    if _AcquireConfigLock_; then
      RG_POLICY_CONFIG_HELD=1
      return 0
    fi

    if [ "$attempt" -eq 1 ]; then
      _Say_ 'DNS policy: waiting for an active configuration edit to finish...'
    fi

    if [ "$attempt" -eq 12 ]; then
      break
    fi

    sleep 1
    attempt=$((attempt + 1))
  done

  _Fail_ 'Configuration lock still unavailable; policy administration deferred'
  return 1
}

_ReleasePolicyConfigLock_() {
  if [ "${RG_POLICY_CONFIG_HELD:-0}" != 1 ]; then
    return 0
  fi

  if ! _ReleaseConfigLock_; then
    return 1
  fi

  RG_POLICY_CONFIG_HELD=0
  return 0
}

# This is an EXIT cleanup for the policy-operation subshell. These ownership
# markers must not be local: BusyBox ash can run an EXIT trap after locals
# leave scope. Never remove another process's locks.
_CleanupPolicyLocks_() {
  _ReleasePolicyConfigLock_ >/dev/null 2>&1 || :
  _ReleasePolicyWANLock_ >/dev/null 2>&1 || :
  _ReleaseMaintenancePriority_ >/dev/null 2>&1 || :
}

# Resolve the human-readable identity of a checked resolver. The provider
# inventory already associates each temporary wanN/backupN ID with its actual
# address, TLS port and authentication hostname. Never expose SPKI pins.
_GetHealthResolverIdentity_() {
  local requested_id id address hostname tls_port extra

  requested_id="$1"
  RG_HEALTH_RESOLVER_ADDRESS=''
  RG_HEALTH_RESOLVER_TLS_PORT=''
  RG_HEALTH_RESOLVER_HOSTNAME=''

  if [ -z "${PROVIDERS:-}" ] || [ ! -r "$PROVIDERS" ] || [ -L "$PROVIDERS" ]; then
    return 1
  fi

  while IFS='|' read -r id address hostname tls_port extra; do
    if [ "$id" != "$requested_id" ]; then
      continue
    fi

    RG_HEALTH_RESOLVER_ADDRESS="$address"
    RG_HEALTH_RESOLVER_TLS_PORT="$tls_port"
    RG_HEALTH_RESOLVER_HOSTNAME="$hostname"
    return 0
  done < "$PROVIDERS"

  return 1
}

# Highlight health-check outcomes in an interactive terminal without changing
# the plain output used by cron, redirected commands or diagnostic logs.
# Include the resolver IP directly in manual results so wanN IDs do not require
# consulting the provider inventory manually.
_PrintHealthCheckResult_() {
  local result details displayed_details resolver_id

  result="$1"
  shift
  details="$*"
  displayed_details="$details"

  if [ "${RG_HEALTH_SHOW_RESOLVERS:-0}" = 1 ]; then
    resolver_id="${details%% *}"

    if _GetHealthResolverIdentity_ "$resolver_id"; then
      displayed_details="$resolver_id [$RG_HEALTH_RESOLVER_ADDRESS:$RG_HEALTH_RESOLVER_TLS_PORT]${details#"$resolver_id"}"
    fi

    if [ "$result" = FAIL ]; then
      RG_HEALTH_FAILED_RECORDS=$((RG_HEALTH_FAILED_RECORDS + 1))

      case " ${RG_HEALTH_FAILED_IDS:-} " in
        *" $resolver_id "*)
          ;;
        *)
          RG_HEALTH_FAILED_IDS="${RG_HEALTH_FAILED_IDS:+$RG_HEALTH_FAILED_IDS }$resolver_id"
          ;;
      esac

      # A resolver can fail during a preferred-pool recovery probe without
      # belonging to the active filtered pool. Preserve that distinction.
      RG_HEALTH_FAILURE_PHASES="${RG_HEALTH_FAILURE_PHASES:-}|$resolver_id:${RG_HEALTH_PROBE_PHASE:-active}|"
    fi
  fi

  # Record the precise time and policy reason of scheduled failures for
  # WebUI history drill-down. This is diagnostic output only: no DNS probes,
  # switching decisions or monitoring counters are changed.
  if [ "$result" = FAIL ] && [ "${RG_WEBUI_RECORD_POLICY_FAILURES:-0}" = 1 ]; then
    local tail qname qtype reason
    resolver_id="${details%% *}"
    tail="${details#* }"
    qname="${tail%% *}"
    tail="${tail#* }"
    qtype="${tail%%:*}"
    reason="${tail#*: }"
    case "$resolver_id:$qtype" in
      *'|'*|*' '*|*'<'*|*'>'*) : ;;
      *)
        # The checked hostname/type come from validated monitoring policy.
        # Do not put arbitrary delimiters into the volatile history feed.
        case "$qname:$reason" in
          *'|'*) : ;;
          *) _Say_ "WEBUI POLICY FAILURE|$(date -u '+%Y-%m-%dT%H:%M:%SZ')|$(date '+%Y-%m-%dT%H:%M:%S%z')|${RG_HEALTH_PROBE_PHASE:-active}|$resolver_id|$qname|$qtype|$reason" ;;
        esac
        ;;
    esac
  fi

  if [ "${RG_HEALTH_COLOR_ENABLED:-0}" != 1 ]; then
    _Say_ "    $result $displayed_details"
    return 0
  fi

  case "$result" in
    PASS)
      # Keep successful detail lines neutral so a red failure stands out.
      printf '    %sPASS%s %s\n' "$RG_GREEN" "$RG_RESET" "$displayed_details"
      ;;
    FAIL)
      # Emphasize the entire failed check, including its reason.
      printf '    %sFAIL %s%s\n' "$RG_RED" "$displayed_details" "$RG_RESET"
      ;;
    *)
      _Say_ "    $result $displayed_details"
      ;;
  esac
}

# A short end-of-check summary keeps failed resolver identities on screen just
# before returning to the menu. This is presentation only: the probe result,
# failover decisions and monitoring counters are not derived from these lists.
_PrintManualHealthSummary_() {
  local resolver_id source phase_text failed_resolvers

  if [ "${RG_HEALTH_SHOW_RESOLVERS:-0}" != 1 ]; then
    return 0
  fi

  _Say_ ''
  _Say_ '----------------------------------------------------------------'
  _Say_ '  DNS HEALTH CHECK SUMMARY'
  _Say_ '----------------------------------------------------------------'

  if [ "${RG_HEALTH_FAILED_RECORDS:-0}" -eq 0 ]; then
    printf '  %sNo failed DNS record checks observed.%s\n' "$RG_GREEN" "$RG_RESET"
    return 0
  fi

  failed_resolvers=0
  for resolver_id in ${RG_HEALTH_FAILED_IDS:-}; do
    failed_resolvers=$((failed_resolvers + 1))
  done

  printf '  %sFAILED: %s resolver(s), %s DNS record check(s)%s\n' \
    "$RG_RED" "$failed_resolvers" "$RG_HEALTH_FAILED_RECORDS" "$RG_RESET"

  for resolver_id in ${RG_HEALTH_FAILED_IDS:-}; do
    source='address unavailable'
    if _GetHealthResolverIdentity_ "$resolver_id"; then
      source="$RG_HEALTH_RESOLVER_ADDRESS:$RG_HEALTH_RESOLVER_TLS_PORT"
    fi

    phase_text=''
    case "${RG_HEALTH_FAILURE_PHASES:-}" in
      *"|$resolver_id:active|"*)
        phase_text='active pool'
        ;;
    esac
    case "${RG_HEALTH_FAILURE_PHASES:-}" in
      *"|$resolver_id:preferred|"*)
        if [ -n "$phase_text" ]; then
          phase_text="$phase_text + preferred recovery"
        else
          phase_text='preferred recovery (not active)'
        fi
        ;;
    esac
    case "${RG_HEALTH_FAILURE_PHASES:-}" in
      *"|$resolver_id:alternate|"*)
        if [ -n "$phase_text" ]; then
          phase_text="$phase_text + alternate"
        else
          phase_text='alternate pool'
        fi
        ;;
    esac

    printf '  %s%-7s %s%s' "$RG_RED" "$resolver_id" "$source" "$RG_RESET"
    if [ -n "${RG_HEALTH_RESOLVER_HOSTNAME:-}" ]; then
      printf '  TLS: %s' "$RG_HEALTH_RESOLVER_HOSTNAME"
    fi
    if [ -n "$phase_text" ]; then
      printf '  [%s]' "$phase_text"
    fi
    printf '\n'
  done

  _Say_ '  See the red FAIL lines above for individual DNS response errors.'
}

_ProbeDNSRecord_() {
  local id qname qtype want_rcode want_count want_value output actual_rcode actual_count response_file
  id="$1"; qname="$2"; qtype="$3"; want_rcode="$4"; want_count="$5"; want_value="$6"
  # A certificate failure may return dig exit status 0: validate the full
  # authenticated transport response before consulting DNS policy fields.
  response_file="$RUNTIME/health-response-$$.txt"
  if ! _RunAuthenticatedDoTQuery_ "$id" "$qname" "$qtype" "$response_file" health; then
    _PrintHealthCheckResult_ FAIL "$id $qname $qtype: authenticated DoT error/timeout"
    rm -f "$response_file"
    return 1
  fi
  output="$(cat "$response_file")"
  rm -f "$response_file"
  actual_rcode="$(printf '%s\n' "$output" | sed -n 's/.*status: \([A-Z][A-Z0-9_]*\),.*/\1/p' | head -n 1)"
  actual_count="$(printf '%s\n' "$output" | awk '/^;; flags:/ { for(i=1;i<=NF;i++) if($i=="ANSWER:") {gsub(/,/,"",$(i+1)); print $(i+1); exit} }')"
  case "$actual_rcode:$actual_count" in
    :*|*:) _PrintHealthCheckResult_ FAIL "$id $qname $qtype: missing DNS header"; return 1 ;;
  esac
  case "$actual_count" in *[!0-9]*|'') _PrintHealthCheckResult_ FAIL "$id $qname $qtype: malformed answer count"; return 1;; esac
  # Policy mismatches are resolver-health evidence, not infrastructure faults.
  # Wrong Plex A/AAAA records must NOT enter a blanket INCONCLUSIVE veto.
  # Switching still requires corroboration and independently healthy alternatives.
  if [ "$want_rcode" != ANY ] && [ "$actual_rcode" != "$want_rcode" ]; then
    _PrintHealthCheckResult_ FAIL "$id $qname $qtype: RCODE $actual_rcode expected $want_rcode (policy mismatch)"
    return 1
  fi
  case "$want_count" in
    ANY)
      # The administrator explicitly chose to ignore the number of answers.
      ;;
    AT_LEAST_1)
      # DNS ANSWER includes aliases such as CNAME, so a nonzero header count
      # does not prove the requested A, AAAA or other record type was returned.
      if [ "$actual_count" -eq 0 ] ||
         ! _HasDNSAnswerRecord_ "$output" "$qtype" '-'; then
        _PrintHealthCheckResult_ FAIL "$id $qname $qtype: no $qtype answer record (expected at least 1; policy mismatch)"
        return 1
      fi
      ;;
    *)
      if [ "$actual_count" != "$want_count" ]; then
        _PrintHealthCheckResult_ FAIL "$id $qname $qtype: ANSWER count $actual_count expected $want_count (policy mismatch)"
        return 1
      fi
      ;;
  esac
  if [ "$want_value" != '-' ]; then
    if ! _HasDNSAnswerRecord_ "$output" "$qtype" "$want_value"; then
      _PrintHealthCheckResult_ FAIL "$id $qname $qtype: expected answer $want_value absent (policy mismatch)"
      return 1
    fi
  fi
  _PrintHealthCheckResult_ PASS "$id $qname $qtype: $actual_rcode answers=$actual_count"
  return 0
}


_NormalizeProbeHostname_() {
  local input host urlport
  input="$1"
  case "$input" in
    https://*) input="${input#https://}" ;;
    http://*) input="${input#http://}" ;;
    *://*) _Fail_ 'Only HTTP(S) URLs or bare hostnames are accepted (DNS only)'; return 2 ;;
  esac
  host="${input%%/*}"
  host="${host%%\?*}"
  host="${host%%\#*}"
  case "$host" in
    *'@'*|*'['*|*']'*) _Fail_ 'Userinfo and bracketed IPv6 URL hosts are not supported'; return 2 ;;
    *:*)
      urlport="${host#*:}"
      case "$urlport" in *:*) _Fail_ 'Invalid URL authority'; return 2 ;; esac
      _IsValidTLSPort_ "$urlport" || { _Fail_ 'Invalid URL port'; return 2; }
      host="${host%%:*}"
      ;;
  esac
  host="${host%.}"
  [ "${#host}" -le 253 ] &&
    printf '%s\n' "$host" | LC_ALL=C grep -Eq '^[_A-Za-z0-9-]+([.][_A-Za-z0-9-]+)*$' &&
    printf '%s\n' "$host" | awk -F. '{for (i=1;i<=NF;i++) if (length($i)>63) exit 1; exit 0}' || {
      _Fail_ 'Invalid DNS hostname in URL or input'; return 2;
    }
  printf '%s\n' "$host"
}


_GetInspectionAnswerRecords_() {
  awk '
    /^;; (ANSWER|AUTHORITY|ADDITIONAL) SECTION:/ {
      has_section=1
      in_answer=($2 == "ANSWER")
      next
    }
    /^;; / {next}
    !/^;/ && NF >= 5 && $2 ~ /^[0-9]+$/ && $3 == "IN" &&
      (in_answer || !has_section) {
        rec=$4
        for (i=5; i<=NF; i++) rec=rec " " $i
        printf "%s\t%s\n", $2, rec
      }
  ' "$1"
}

_InspectDNSResponse_() {
  local id hostname rr display file code count ttl policy_type
  local answers capturefile source_ip code_colour count_colour ttl_colour policy_colour first_value
  id="$1"; hostname="$2"; rr="$3"; display="$4"; capturefile="${5:-}"; source_ip="${6:-$id}"
  file="$RUNTIME/inspection-$$.txt"
  if ! _RunAuthenticatedDoTQuery_ "$id" "$hostname" "$rr" "$file" inspection; then
    printf '    %-6s %-10s %7s %7s  %s\n' "$rr" 'QUERY ERROR' '-' '-' '-'
    _Say_ '      ERROR: Authenticated DoT query failed, timed out or had no verified response.'
    [ "$display" = full ] && cat "$file"
    return 1
  fi
  code="$(sed -n 's/.*status: \([A-Z][A-Z0-9_]*\),.*/\1/p' "$file" | head -n 1)"
  count="$(awk '/^;; flags:/ {for(i=1;i<=NF;i++) if($i=="ANSWER:") {gsub(/,/,"",$(i+1)); print $(i+1); exit}}' "$file")"
  if [ -z "$code" ] || [ -z "$count" ]; then
    printf '    %-6s %-10s %7s %7s  %s\n' "$rr" 'BAD HEADER' '-' '-' '-'
    _Say_ '      ERROR: No valid DNS response header.'
    [ "$display" = full ] && cat "$file"
    return 1
  fi
  answers="$(_GetInspectionAnswerRecords_ "$file")"
  ttl="$(printf '%s\n' "$answers" | awk -F'\t' '
    $1 ~ /^[0-9]+$/ {if (!found || $1 < min) min=$1; found=1}
    END {if (found) printf "%ss",min; else print "-"}
  ')"
  policy_type='-'
  if [ -r "$CHECKS" ] && awk -F'|' -v n="$hostname" -v t="$rr" \
    '$1 !~ /^#/ && $1==n && $2==t {found=1; exit} END {exit !found}' "$CHECKS"; then
    policy_type='SET'
  fi
  case "$code" in
    NOERROR) code_colour="$RG_GREEN" ;;
    NXDOMAIN) code_colour="$RG_CYAN" ;; # Valid expected NXDOMAIN is possible.
    SERVFAIL|REFUSED|FORMERR|NOTIMP) code_colour="$RG_RED" ;;
    *) code_colour="$RG_YELLOW" ;;
  esac
  case "$count" in 0) count_colour="$RG_CYAN" ;; *) count_colour="$RG_GREEN" ;; esac
  ttl_colour="$RG_YELLOW"
  if [ "$policy_type" = SET ]; then policy_colour="$RG_GREEN"
  else policy_colour="$RG_YELLOW"; fi
  printf '    %-6s %s%-10s%s %s%7s%s %s%7s%s  %s%s%s\n' \
    "$rr" "$code_colour" "$code" "$RG_RESET" \
    "$count_colour" "$count" "$RG_RESET" \
    "$ttl_colour" "$ttl" "$RG_RESET" \
    "$policy_colour" "$policy_type" "$RG_RESET"
  if [ -n "$answers" ]; then
    printf '%s\n' "$answers" | awk -F'\t' -v data_color="$RG_CYAN" -v reset="$RG_RESET" '
      NF > 1 {
        shown++
        if (shown > 8) next
        data=$2
        label="      Data: "
        while (length(data) > 52) {
          printf "%s%s%s%s\n",label,data_color,substr(data,1,52),reset
          data=substr(data,53)
          label="            "
        }
        printf "%s%s%s%s\n",label,data_color,data,reset
      }
      END {if (shown>8) printf "      ... %d more records (use full view)\n",shown-8}
    '
  else
    if [ "$code" = NOERROR ] && [ "$count" = 0 ]; then
      printf '      Data: %s(none; NOERROR with no answer records)%s\n' "$RG_CYAN" "$RG_RESET"
    else
      printf '      Data: %s(no answer records)%s\n' "$RG_CYAN" "$RG_RESET"
    fi
  fi
  if [ "$policy_type" = SET ]; then
    awk -F'|' -v n="$hostname" -v t="$rr" -v col="$RG_CYAN" -v green="$RG_GREEN" -v reset="$RG_RESET" '
      $1 !~ /^#/ && $1==n && $2==t {
        printf "      Policy: %s%s%s expects %s%s%s / %s%s%s answer(s) / %s%s%s\n",green,$1,reset,col,$3,reset,col,$4,reset,col,$5,reset
      }
    ' "$CHECKS"
  else
    printf '      Policy: %sNOT MONITORED%s (no automatic failover from this query)\n' "$RG_YELLOW" "$RG_RESET"
  fi
  awk '/EDE:/ {sub(/^[;[:space:]]+/, ""); printf "      Extended error: %s\n",$0}' "$file"
  if [ "$display" = full ]; then
    _Say_ '      --- Full dig response ---'
    cat "$file"
    _Say_ '      --- End full response ---'
  fi
  if [ -n "$capturefile" ]; then
    case "$rr" in
      A|AAAA)
        first_value="$(printf '%s\n' "$answers" | awk -F '\t' -v kind="$rr" '
          index($2, kind " ")==1 {print substr($2,length(kind)+2); exit}')"
        if ! _IsSafeToken_ "$first_value"; then first_value='-'; fi
        printf '%s|%s|%s|%s|%s|%s\n' \
          "$source_ip" "$hostname" "$rr" "$code" "$count" "$first_value" >> "$capturefile" || return 1
        ;;
    esac
  fi
  return 0
}

_InspectDNS_() (
  local raw target requested type id ip tls tlsport extra rc rr display capturefile
  raw="${1:-}"; type="${2:-BOTH}"; requested="${3:-all}"
  capturefile="${5:-}"
  case "${4:-summary}" in
    [sS][uU][mM][mM][aA][rR][yY]) display=summary ;;
    [fF][uU][lL][lL]) display=full ;;
    *) _Fail_ "Output format must be summary or full (received: ${4:-<empty>})"; return 2 ;;
  esac
  [ -n "$raw" ] || { _Fail_ 'Usage: probe <hostname-or-HTTP(S)-URL> [BOTH|TYPE] [provider-id|all] [summary|full]'; return 2; }
  target="$(_NormalizeProbeHostname_ "$raw")" || return 2
  _SetMenuPalette_
  type="$(printf '%s\n' "$type" | awk '{print toupper($0)}')"
  case "$type" in
    BOTH|A+AAAA) type=BOTH ;;
    *) _IsValidRecordType_ "$type" || { _Fail_ "Invalid DNS record type: $type"; return 2; } ;;
  esac
  case "$requested" in ALL|all|'') requested=all ;; esac
  _RequireProbeDependencies_ || return 1

  # Short admission lock prevents a concurrent uninstall from removing shared
  # configuration before this inspector has acquired its private directory.
  RG_INSPECT_CONFIG_HELD=0
  RG_INSPECT_DIR=''
  trap '_CleanupInspectorSession_' EXIT HUP INT TERM
  inspect_try=1
  while ! _AcquireConfigLock_; do
    if [ "$inspect_try" -ge 6 ]; then
      _Fail_ 'Configuration commit or maintenance in progress; inspector start deferred'
      return 1
    fi
    sleep 1
    inspect_try=$((inspect_try + 1))
  done
  RG_INSPECT_CONFIG_HELD=1
  if [ -L "$RUNTIME/inspectors" ]; then return 1; fi
  mkdir -p "$RUNTIME/inspectors" || return 1
  RG_INSPECT_DIR="$RUNTIME/inspectors/$$"
  [ ! -e "$RG_INSPECT_DIR" ] && [ ! -L "$RG_INSPECT_DIR" ] || return 1
  mkdir "$RG_INSPECT_DIR" || return 1
  PROVIDERS="$RG_INSPECT_DIR/providers.tsv"
  _PrepareProviders_ || return 1
  if ! _ReleaseConfigLock_; then
    _Fail_ 'Inspector could not release short admission lock'
    return 1
  fi
  RG_INSPECT_CONFIG_HELD=0

  if [ "$requested" != all ]; then
    _IsValidID_ "$requested" && _GetProviderInfo_ "$requested" >/dev/null || {
      _Fail_ "Unknown configured provider: $requested (run discover)"; return 2;
    }
  fi
  if [ -n "$capturefile" ]; then
    [ -f "$capturefile" ] && [ ! -L "$capturefile" ] || {
      _Fail_ 'Unsafe inspector result file'; return 1; }
  fi
  _Say_ ''
  _Say_ '================ DNS RESPONSE INSPECTOR ================'
  printf 'DNS inspection: %s%s%s | types=%s%s%s | provider=%s%s%s\n' \
    "$RG_CYAN" "$target" "$RG_RESET" \
    "$RG_YELLOW" "$type" "$RG_RESET" \
    "$RG_CYAN" "$requested" "$RG_RESET"
  printf 'View: %s | Strict authenticated DNS-over-TLS | %sREAD ONLY%s\n' \
    "$display" "$RG_GREEN" "$RG_RESET"
  _Say_ 'RCODE/answer data are OBSERVED; policy expectations are not evaluated.'
  _Say_ '--------------------------------------------------------'
  rc=0
  while IFS='|' read -r id ip tls tlsport extra; do
    [ -n "$id" ] || continue
    [ "$requested" = all ] || [ "$requested" = "$id" ] || continue
    _Say_ ''
    _Say_ '--------------------------------------------------------'
    printf '  %s%s:%s%s  (Strict DoT)\n' \
      "$RG_CYAN" "$ip" "$tlsport" "$RG_RESET"
    printf '  TLS authentication: %s%s%s\n' "$RG_CYAN" "$tls" "$RG_RESET"
    _Say_ ''
    _Say_ '    TYPE   RCODE       ANSWERS     TTL  POLICY'
    _Say_ '    ------ ---------- ------- -------  ------'
    if [ "$type" = BOTH ]; then
      for rr in A AAAA; do
        _InspectDNSResponse_ "$id" "$target" "$rr" "$display" "$capturefile" "$ip" || rc=1
        [ "$display" = summary ] && _Say_ ''
      done
    else
      _InspectDNSResponse_ "$id" "$target" "$type" "$display" "$capturefile" "$ip" || rc=1
    fi
  done < "$PROVIDERS"
  _Say_ ''
  _Say_ 'Inspection completed without changing configuration, WAN DNS, or failure counters.'
  [ "$display" = summary ] && _Say_ 'For raw headers/authority/EDE details: probe <host> BOTH all full'
  return "$rc"
)


# Parse *every* resolver, then validate every address before emitting any
# result. Avoid accepting a valid IPv4 prefix when a later IPv6 entry is bad.
# Preserve the exact serialized NVRAM list for snapshots, filters and rollback.
_ParseDNSRulelist_() {
  local parsed ip port host pin format rest

  # Parse the entire NVRAM list before producing any output. A later invalid
  # entry must invalidate the entire list, not leave a usable partial prefix.
  # The parsed text stays shell-local, so nested calls need no shared tmp file.
  parsed="$(awk '
    BEGIN {
      FS = "<"
      OFS = "|"
      err = 0
    }

    {
      if ($1 != "") {
        err = 1
      }

      for (i = 2; i <= NF; i++) {
        if ($i == "") {
          err = 1
          break
        }

        fields = split($i, record, ">")
        if (fields != 3 && fields != 4) {
          err = 1
          break
        }

        if (expected == 0) {
          expected = fields
        }

        # An empty ASUS GUI TLS port means 853. Normalize comparison only;
        # the original rulelist (including pin) remains untouched on disk.
        if (record[2] == "") {
          record[2] = "853"
        }

        if (fields != expected || record[1] == "" || record[3] == "") {
          err = 1
          break
        }
        if (record[1] !~ /^[0-9A-Fa-f:.]+$/ ||
            record[2] !~ /^[0-9]+$/ ||
            record[3] !~ /^[A-Za-z0-9.-]+$/) {
          err = 1
          break
        }

        pin = (fields == 4 ? record[4] : "")
        print record[1], record[2], record[3], pin, fields
        count++
      }
    }

    END {
      if (err || count == 0) {
        exit 1
      }
    }
  ')" || return 1

  if [ -z "$parsed" ]; then
    return 1
  fi

  # Validate the complete parsed list before emitting it to any caller.
  # Here-doc input avoids the shell state loss associated with a pipeline.
  while IFS='|' read -r ip port host pin format rest; do
    if ! _IsValidIP_ "$ip" || ! _IsValidTLSPort_ "$port" ||
       ! _IsValidDomain_ "$host" || [ -n "${rest:-}" ]; then
      return 1
    fi
  done <<RG_PARSED_RULELIST
$parsed
RG_PARSED_RULELIST

  printf '%s\n' "$parsed"
}

# Prevent accidental reuse of an old, partial preferred snapshot on a
# previously IPv4-only build. Refuse all managed switching until the saved
# provider roster exactly represents the entire original NVRAM serialization.
_ValidatePreferredSnapshot_() {
  local parsed

  # Both halves of the preferred snapshot must be complete and regular files.
  if [ ! -s "$PREF_RULELIST" ] || [ ! -s "$PREF_PROVIDERS" ] ||
     [ -L "$PREF_RULELIST" ] || [ -L "$PREF_PROVIDERS" ]; then
    return 1
  fi

  parsed="$RUNTIME/validate-preferred-$$"
  if [ -e "$parsed" ] || [ -L "$parsed" ]; then
    return 1
  fi

  if ! _ParseDNSRulelist_ < "$PREF_RULELIST" > "$parsed"; then
    rm -f "$parsed"
    return 1
  fi

  # Match the complete router list to the saved providers, in exactly the
  # same order. Case-folded identity comparisons support IPv6 hexadecimal.
  if ! awk -F'|' '
    NR == FNR {
      original[++expected_count] = $1 "|" $2 "|" $3
      next
    }

    {
      if ($1 !~ /^wan[0-9]+$/ || NF != 5) {
        invalid = 1
      } else {
        saved_count++
        expected_id = "wan" saved_count
        observed_identity = tolower($2 "|" $5 "|" $3)
        expected_identity = tolower(original[saved_count])
        if ($1 != expected_id || expected_identity != observed_identity) {
          invalid = 1
        }
      }
    }

    END {
      if (invalid || saved_count == 0 || saved_count != expected_count) {
        exit 1
      }
    }
  ' "$parsed" "$PREF_PROVIDERS"; then
    rm -f "$parsed"
    return 1
  fi

  rm -f "$parsed"
}

_IsStrictProductionDoT_() {
  [ -r "$WAN_STUBBY_CONFIG" ] || return 1
  grep -q '^tls_authentication: GETDNS_AUTHENTICATION_REQUIRED' "$WAN_STUBBY_CONFIG" || return 1
  awk '
    /^dns_transport_list:/ {found=1; inside=1; next}
    inside && /^  - / {if ($2 != "GETDNS_TRANSPORT_TLS") bad=1; tls++ ; next}
    inside && /^[^[:space:]]/ {inside=0}
    END{exit(found && tls==1 && !bad)?0:1}
  ' "$WAN_STUBBY_CONFIG"
}

_ReadNVRAM_() { nvram get "$1"; }

_GetRouterIPv6Mode_() {
  local service
  service="$(_ReadNVRAM_ ipv6_service 2>/dev/null)" || { _Say_ unknown; return 0; }
  case "$service" in
    disabled) _Say_ disabled ;;
    '') _Say_ unknown ;;
    *) _Say_ enabled ;;
  esac
}

# Only initialize a bundled default policy; never rewrite customized checks.
_InitializeDefaultDNSPolicy_() {
  local mode
  mode="$(_GetRouterIPv6Mode_)"
  if [ "$mode" = enabled ] && [ ! -e "$POLICY_APPROVAL" ] && [ ! -L "$POLICY_APPROVAL" ] && awk -F'|' '
      $0 !~ /^#/ && NF {n++; if ($0 != "a.root-servers.net|A|NOERROR|AT_LEAST_1|-") bad=1}
      END {exit !(n==1 && !bad)}' "$CHECKS"; then
    _ChangeTSVFile_ "$CHECKS" check add 'a.root-servers.net|AAAA' \
      'a.root-servers.net|AAAA|NOERROR|ANY|-' >/dev/null || return 1
  fi
  case "$mode" in
    enabled) _Say_ '  Router IPv6: Enabled' ;;
    disabled) _Say_ '  Router IPv6: Disabled' ;;
    *) _Say_ '  Router IPv6: Unknown (using IPv4-first defaults)' ;;
  esac
}

# No NVRAM commit: managed failovers are temporary across router restarts.
_ReadWANRulelist_() { _ReadNVRAM_ dnspriv_rulelist; }

# The preferred endpoint list stays stable even while production uses backups.
_EnrollPreferredDNS_() {
  local raw parsed expected count
  if [ -e "$PREF_RULELIST" ] || [ -e "$PREF_PROVIDERS" ]; then
    if [ -r "$PREF_RULELIST" ] && [ -r "$PREF_PROVIDERS" ]; then
      if ! _ValidatePreferredSnapshot_; then
        _Fail_ 'Existing preferred DNS snapshot does not represent a complete IPv4/IPv6 resolver list; re-enrollment required'
        return 1
      fi
      _Say_ 'Preferred WAN snapshot already enrolled; not overwriting it.'
      return 0
    fi
    _Fail_ 'Incomplete preferred WAN snapshot; refusing to overwrite or proceed'
    return 1
  fi
  [ "$(_ReadNVRAM_ dnspriv_enable)" = 1 ] || { _Fail_ 'DNS Privacy must be enabled before enrollment'; return 1; }
  _IsStrictProductionDoT_ || { _Fail_ 'Production WAN Stubby must be Strict TLS before enrollment'; return 1; }
  _ValidateConfiguration_ || return 1
  raw="$(_ReadWANRulelist_)"
  parsed="$RUNTIME/enroll-rulelist-$$"
  printf '%s\n' "$raw" | _ParseDNSRulelist_ > "$parsed" || { rm -f "$parsed"; _Fail_ 'Unrecognized dnspriv_rulelist serialization'; return 1; }
  count="$(wc -l < "$parsed" | tr -d ' ')"
  expected="$(awk -F'|' '$1 ~ /^wan[0-9]+$/ {n++} END{print n+0}' "$PROVIDERS")"
  [ "$count" = "$expected" ] || { rm -f "$parsed"; _Fail_ 'WAN NVRAM and generated Stubby provider counts disagree'; return 1; }
  if ! awk -F'|' 'NR==FNR {a[FNR]=$2"|"$4"|"$3; next}
      {if (tolower(a[FNR]) != tolower($1"|"$2"|"$3)) bad=1; n++}
      END {exit bad?1:0}' "$PROVIDERS" "$parsed"; then
    rm -f "$parsed"; _Fail_ 'WAN NVRAM and Stubby provider order differ'; return 1
  fi
  mkdir -p "$STATE_DIR" || { rm -f "$parsed"; return 1; }
  # Durable schema-5 snapshots retain a numeric, historical listener-port
  # column for safe rollback to older builds. Direct DoT does not bind or use
  # these values, and its runtime inventory has no listener-port column.
  (umask 077; printf '%s\n' "$raw" > "$PREF_RULELIST.new.$$";     awk -F'|' '$1 ~ /^wan[0-9]+$/ {printf "%s|%s|%s|%d|%s\n",$1,$2,$3,53053+substr($1,4),$4}' "$PROVIDERS" > "$PREF_PROVIDERS.new.$$") || return 1
  mv "$PREF_RULELIST.new.$$" "$PREF_RULELIST" || return 1
  mv "$PREF_PROVIDERS.new.$$" "$PREF_PROVIDERS" || return 1
  rm -f "$parsed"
  _Say_ 'Captured the preferred router-wide WAN DoT list and its identities.'
  _Say_ 'No WAN, DNSMasq, DNS Director, or production Stubby setting was changed.'
}

# Rebuild the *entire* preferred upstream list from the live ASUS DNS Privacy
# rulelist and the active production Stubby config. Do not use previously saved
# provider identities when validating a GUI change.
_BuildLivePreferredProviders_() {
  local raw output parsed live ip port name format extra n
  raw="$1"; output="$2"
  parsed="$RUNTIME/sync-parsed-$$"; live="$RUNTIME/sync-live-$$"
  [ ! -e "$parsed" ] && [ ! -L "$parsed" ] &&
    [ ! -e "$live" ] && [ ! -L "$live" ] || return 1
  printf '%s\n' "$raw" | _ParseDNSRulelist_ > "$parsed" || {
    rm -f "$parsed"; _Fail_ 'Changed WAN DNS rulelist cannot be parsed'; return 1; }
  _ParseWANUpstreams_ > "$live" || {
    rm -f "$parsed" "$live"; return 1; }
  [ -s "$live" ] && [ -s "$parsed" ] || {
    rm -f "$parsed" "$live"; return 1; }
  # Every IPv4/IPv6 endpoint, TLS port, and hostname must agree in order.
  if ! awk -F'|' 'NR==FNR {a[FNR]=$1"|"$2"|"$3; m++; next}
      {n++; if (tolower(a[FNR])!=tolower($1"|"$3"|"$2)) bad=1}
      END {exit (bad || n!=m || n==0)?1:0}' "$parsed" "$live"; then
    rm -f "$parsed" "$live"
    _Fail_ 'WAN NVRAM and production Stubby resolver identity/order do not agree'
    return 1
  fi
  : > "$output" || { rm -f "$parsed" "$live"; return 1; }
  n=0
  while IFS='|' read -r ip port name extra format; do
    _IsValidIP_ "$ip" && _IsValidTLSPort_ "$port" &&
      _IsValidDomain_ "$name" && [ -n "$format" ] || {
        rm -f "$parsed" "$live" "$output"
        _Fail_ 'Only complete, validated IPv4/IPv6 Strict DoT resolver identities can be adopted'
        return 1
      }
    n=$((n+1))
    # Keep numeric legacy snapshot metadata compatible with older releases.
    # No localhost socket or temporary Stubby process uses this value.
    printf 'wan%s|%s|%s|%s|%s\n' "$n" "$ip" "$name" "$((53053+n))" "$port" >> "$output" || {
      rm -f "$parsed" "$live" "$output"; return 1; }
  done < "$parsed"
  rm -f "$parsed" "$live"
  [ "$n" -gt 0 ]
}

# Caller owns WAN_LOCK. Adopt only externally edited, fully verified Strict DoT
# state. Never touch NVRAM; block known managed transactions and unknown recovery.
# An on-disk intent allows a later check to complete a two-file snapshot update
# safely if power is lost between writes. Existing policy approval is NOT renewed.
_SyncPreferredWANLocked_() {
  local raw candidates staging changed
  if [ ! -e "$PREF_RULELIST" ] && [ ! -L "$PREF_RULELIST" ] &&
     [ ! -e "$PREF_PROVIDERS" ] && [ ! -L "$PREF_PROVIDERS" ]; then
    return 0  # Initial enrollment remains the job of Quick Setup.
  fi
  [ -s "$PREF_RULELIST" ] && [ -s "$PREF_PROVIDERS" ] &&
    [ -f "$PREF_RULELIST" ] && [ -f "$PREF_PROVIDERS" ] &&
    [ ! -L "$PREF_RULELIST" ] && [ ! -L "$PREF_PROVIDERS" ] || {
      _Fail_ 'Incomplete or unsafe preferred snapshot; synchronization blocked'; return 1; }
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
    [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ] || {
      _Fail_ 'Unresolved WAN transaction/recovery hold; preferred snapshot preserved'; return 1; }
  [ "$(_ReadNVRAM_ dnspriv_enable)" = 1 ] &&
    [ "$(_ReadNVRAM_ dnspriv_profile)" = 1 ] && _IsStrictProductionDoT_ || {
      _Fail_ 'Strict authenticated production DoT not verified; cannot adopt WAN change'; return 1; }
  raw="$(_ReadWANRulelist_)" || return 1
  [ -n "$raw" ] || return 1
  # A currently tracked ResolvGuard backup is not an external GUI change.
  if [ "$raw" != "$(cat "$PREF_RULELIST")" ] &&
     { [ -e "$ACTIVE_POOL" ] || [ -L "$ACTIVE_POOL" ] ||
       [ -e "$ACTIVE_RULELIST" ] || [ -L "$ACTIVE_RULELIST" ]; }; then
    [ -f "$ACTIVE_POOL" ] && [ ! -L "$ACTIVE_POOL" ] &&
      [ -f "$ACTIVE_RULELIST" ] && [ ! -L "$ACTIVE_RULELIST" ] || {
        _Fail_ 'Incomplete managed backup ownership; cannot auto-adopt'; return 1; }
    if [ "$raw" = "$(cat "$ACTIVE_RULELIST")" ]; then return 0; fi
  fi
  candidates="$RUNTIME/sync-candidate-$$"
  [ ! -e "$candidates" ] && [ ! -L "$candidates" ] || return 1
  _BuildLivePreferredProviders_ "$raw" "$candidates" || return 1
  # An ASUS GUI change can still be settling while Stubby restarts. Re-check
  # after the file comparison, not after writing the saved state.
  if [ "$raw" != "$(_ReadWANRulelist_)" ] || ! _IsStrictProductionDoT_; then
    rm -f "$candidates"
    _Fail_ 'WAN configuration changed during synchronization; retry next check'
    return 1
  fi
  changed=1
  if [ "$raw" = "$(cat "$PREF_RULELIST")" ] &&
     awk -F'|' '
       NR==FNR {identity[FNR]=$1 "|" tolower($2) "|" tolower($3) "|" tolower($5); expected++; next}
       {observed++; if (identity[FNR] != $1 "|" tolower($2) "|" tolower($3) "|" tolower($5)) mismatch=1}
       END {exit (mismatch || observed!=expected || observed==0)?1:0}
     ' "$PREF_PROVIDERS" "$candidates"; then changed=0; fi
  if [ "$changed" -eq 0 ] && [ ! -e "$PREFERRED_SYNC" ] && [ ! -L "$PREFERRED_SYNC" ]; then
    # A manual GUI return to the enrolled preferred pool clears stale tracking.
    if [ -e "$ACTIVE_POOL" ] || [ -e "$ACTIVE_RULELIST" ]; then
      [ ! -L "$ACTIVE_POOL" ] && [ ! -L "$ACTIVE_RULELIST" ] || {
        rm -f "$candidates"; return 1; }
      rm -f "$ACTIVE_POOL" "$ACTIVE_RULELIST" || {
        rm -f "$candidates"; return 1; }
    fi
    rm -f "$candidates"
    return 0
  fi
  [ ! -L "$PREFERRED_SYNC" ] || { rm -f "$candidates"; return 1; }
  if [ -e "$PREFERRED_SYNC" ]; then
    [ -d "$PREFERRED_SYNC" ] &&
      [ -f "$PREFERRED_SYNC/rulelist" ] &&
      [ -f "$PREFERRED_SYNC/providers" ] &&
      [ ! -L "$PREFERRED_SYNC/rulelist" ] &&
      [ ! -L "$PREFERRED_SYNC/providers" ] &&
      [ "$raw" = "$(cat "$PREFERRED_SYNC/rulelist")" ] &&
      cmp -s "$candidates" "$PREFERRED_SYNC/providers" || {
        rm -f "$candidates"
        _Fail_ 'Incomplete/interrupted preferred synchronization; WAN change not accepted'
        return 1
      }
  else
    staging="$STATE_DIR/.preferred-sync-$$"
    [ ! -e "$staging" ] && [ ! -L "$staging" ] || {
      rm -f "$candidates"; return 1; }
    (umask 077; mkdir "$staging" &&
      printf '%s\n' "$raw" > "$staging/rulelist" &&
      cp "$candidates" "$staging/providers") || {
        rm -rf "$staging"; rm -f "$candidates"; return 1; }
    mv "$staging" "$PREFERRED_SYNC" || {
      rm -rf "$staging"; rm -f "$candidates"; return 1; }
  fi
  # Two replaces are not atomic as a pair. The intent remains until both
  # commits succeed, making the operation retryable after interruption.
  (umask 077; cp "$PREFERRED_SYNC/rulelist" "$PREF_RULELIST.new.$$" &&
    cp "$PREFERRED_SYNC/providers" "$PREF_PROVIDERS.new.$$") || {
      rm -f "$PREF_RULELIST.new.$$" "$PREF_PROVIDERS.new.$$" "$candidates"; return 1; }
  mv "$PREF_RULELIST.new.$$" "$PREF_RULELIST" &&
    mv "$PREF_PROVIDERS.new.$$" "$PREF_PROVIDERS" || {
      rm -f "$PREF_RULELIST.new.$$" "$PREF_PROVIDERS.new.$$" "$candidates"; return 1; }
  rm -f "$PREFERRED_SYNC/rulelist" "$PREFERRED_SYNC/providers" &&
    rmdir "$PREFERRED_SYNC" || { rm -f "$candidates"; return 1; }
  rm -f "$candidates" "$ACTIVE_POOL" "$ACTIVE_RULELIST" \
    "$RUNTIME/syslog-health-state" "$RUNTIME/last-healthy-syslog" "$MEMBER_HISTORY" || return 1
  failures=0; recoveries=0
  _WriteMonitoringState_ || return 1
  _LogEvent_ notice 'DNS PREFERRED UPDATED: adopted current ASUS WAN Strict DoT resolver list without WAN writes; policy approval must be renewed before unattended failover'
  return 0
}

_SyncPreferredWAN_() (
  if ! _AcquireWANLock_; then return 1; fi
  trap '_ReleaseWANLock_ >/dev/null 2>&1 || :' EXIT HUP INT TERM
  _SyncPreferredWANLocked_
)

# A filtered WAN pool is an exact, ordered subset of the user's original
# authenticated WAN rulelist. Never synthesize identities or strip TLS pins.
_IsPreferredSubsetRulelist_() {
  local proposed
  proposed="$1"
  [ -s "$PREF_RULELIST" ] && [ -n "$proposed" ] || return 1
  printf '%s\n' "$proposed" | _ParseDNSRulelist_ >/dev/null || return 1
  awk -v original="$(cat "$PREF_RULELIST")" -v candidate="$proposed" 'BEGIN {
    total=split(original, a, "<"); n=split(candidate, b, "<")
    if (a[1]!="" || b[1]!="" || n<2 || n>=total) exit 1
    j=2
    for (i=2;i<=n;i++) {
      while (j<=total && a[j]!=b[i]) j++
      if (j>total) exit 1
      j++
    }
    exit 0
  }'
}

# During a switch the durable transaction is the source of truth for the
# candidate; after commit the owned active-rulelist is the source of truth.
_GetFilteredRulelist_() {
  local pool value
  pool="$1"
  case "$pool" in filtered1|filtered2) :;; *) return 1;; esac
  if [ -f "$PENDING_TRANSACTION/to-pool" ] &&
     [ ! -L "$PENDING_TRANSACTION" ] &&
     [ ! -L "$PENDING_TRANSACTION/to-pool" ] &&
     [ ! -L "$PENDING_TRANSACTION/to-rulelist" ] &&
     [ "$(cat "$PENDING_TRANSACTION/to-pool")" = "$pool" ]; then
    value="$(cat "$PENDING_TRANSACTION/to-rulelist")" || return 1
  elif [ -f "$ACTIVE_POOL" ] && [ -f "$ACTIVE_RULELIST" ] &&
       [ ! -L "$ACTIVE_POOL" ] && [ ! -L "$ACTIVE_RULELIST" ] &&
       [ "$(cat "$ACTIVE_POOL")" = "$pool" ]; then
    value="$(cat "$ACTIVE_RULELIST")" || return 1
  else
    return 1
  fi
  _IsPreferredSubsetRulelist_ "$value" || return 1
  printf '%s\n' "$value"
}

# Compare a managed subset against the exact enrolled ASUS WAN rulelist.
# Match complete serialized records, including any SPKI pin, but return only
# the endpoint identity for display. Pins must not be copied into syslog.
_ListExcludedPreferredDNSMembers_() {
  local active preferred

  active="$1"

  if [ ! -s "$PREF_RULELIST" ] || [ -L "$PREF_RULELIST" ]; then
    return 1
  fi

  preferred="$(cat "$PREF_RULELIST")" || return 1

  awk -v preferred="$preferred" -v active="$active" '
    BEGIN {
      active_count = split(active, active_members, "<")
      preferred_count = split(preferred, preferred_members, "<")

      for (i = 2; i <= active_count; i++) {
        active_inventory[active_members[i]]++
      }

      for (i = 2; i <= preferred_count; i++) {
        entry = preferred_members[i]

        if (active_inventory[entry] > 0) {
          active_inventory[entry]--
          continue
        }

        field_count = split(entry, fields, ">")
        if (field_count != 3 && field_count != 4) {
          exit 1
        }

        port = fields[2]
        if (port == "") {
          port = "853"
        }

        printf "%s|%s|%s\n", fields[1], port, fields[3]
      }
    }
  '
}

# Emit details only after a verified WAN switch (not on each cron probe).
# filtered1/filtered2 are rotating state labels, not permanent server lists.
_LogFilteredDNSMembership_() {
  local old_pool new_pool previous desired excluded count active_count preferred_count
  local address port tls_hostname

  old_pool="$1"
  new_pool="$2"
  previous="$3"
  desired="$4"

  case "$new_pool" in
    filtered1|filtered2)
      excluded="$(_ListExcludedPreferredDNSMembers_ "$desired")" || return 1
      ;;
    preferred)
      case "$old_pool" in
        filtered1|filtered2)
          excluded="$(_ListExcludedPreferredDNSMembers_ "$previous")" || return 1
          ;;
        *)
          return 0
          ;;
      esac
      ;;
    *)
      return 0
      ;;
  esac

  count="$(printf '%s\n' "$excluded" | awk 'NF { n++ } END { print n + 0 }')"
  preferred_count="$(awk -F '<' '{ print NF - 1; exit }' "$PREF_RULELIST")"
  active_count="$(printf '%s\n' "$desired" | awk -F '<' '{ print NF - 1; exit }')"

  if [ "$new_pool" = preferred ]; then
    _LogEvent_ notice "DNS FILTERED RECOVERY: pool=preferred; restored=$count; active=$active_count/$preferred_count"
  else
    _LogEvent_ notice "DNS FILTERED MEMBERSHIP: pool=$new_pool; active=$active_count/$preferred_count; excluded=$count"
  fi

  if [ -z "$excluded" ]; then
    return 0
  fi

  while IFS='|' read -r address port tls_hostname; do
    if [ "$new_pool" = preferred ]; then
      _LogEvent_ notice "DNS RESOLVER RESTORED: address=$address port=$port tls_auth=$tls_hostname"
    else
      _LogEvent_ warning "DNS RESOLVER EXCLUDED: pool=$new_pool address=$address port=$port tls_auth=$tls_hostname"
    fi
  done <<EOF_EXCLUDED_MEMBERS
$excluded
EOF_EXCLUDED_MEMBERS
}

# Construct the filtered list directly from the original NVRAM serialization.
# The ID file contains only confirmed healthy wanN member IDs.
_BuildFilteredRulelistFromMembers_() {
  local ids candidate
  ids="$1"
  [ -s "$ids" ] || return 1
  candidate="$(awk -F'<' 'NR==FNR {
      if ($1 !~ /^wan[0-9]+$/ || seen[$1]++) {bad=1; next}
      indexnum=substr($1,4)+0; keep[indexnum]=1; next
    }
    { if (bad || $1!="") exit 1; for (i=2;i<=NF;i++) if (keep[i-1]) printf "<%s",$i }
    END {print ""}' "$ids" "$PREF_RULELIST")" || return 1
  _IsPreferredSubsetRulelist_ "$candidate" || return 1
  printf '%s\n' "$candidate"
}

# Observe each active upstream independently. Confirmed DNS answer mismatches,
# SERVFAIL and timeout are resolver failures, not infrastructure conditions.
_ProbeWANMemberStatuses_() {
  local pool destination members id ip tls tport extra qname qtype rcode count value result state overall
  pool="$1"; destination="$2"; overall=0
  members="$RUNTIME/wan-members-$$"
  : > "$destination" || return 1
  _GetPoolMembers_ "$pool" > "$members" || { rm -f "$members" "$destination"; return 1; }
  [ -s "$members" ] || { rm -f "$members" "$destination"; return 1; }
  while IFS='|' read -r id ip tls tport extra; do
    state=PASS
    while IFS='|' read -r qname qtype rcode count value extra; do
      case "$qname" in ''|\#*) continue;; esac
      if _ProbeDNSRecord_ "$id" "$qname" "$qtype" "$rcode" "$count" "$value"; then :
      else
        result=$?
        if [ "$result" -eq 2 ]; then state=INCONCLUSIVE
        elif [ "$state" = PASS ]; then state=FAIL
        fi
      fi
    done < "${RG_MONITOR_CHECKS:-$CHECKS}"
    printf '%s|%s\n' "$id" "$state" >> "$destination" || { rm -f "$members"; return 1; }
    if [ "$state" = INCONCLUSIVE ]; then overall=2
    elif [ "$state" = FAIL ] && [ "$overall" -eq 0 ]; then overall=1
    fi
  done < "$members"
  rm -f "$members"
  return "$overall"
}

# Record up to six independent observations per active WAN member in /tmp.
# A single PASS must not erase evidence of intermittent FAIL. No JFFS writes.
# The fingerprint changes with either the live WAN rulelist or approved checks,
# and prevents stale histories authorizing a later unrelated pool/configuration.
_UpdateWANHistory_() {
  local pool first second fingerprint previous step next data source now last ttl
  pool="$1"; first="$2"; second="${3:-}"
  now="$(date -u +%s 2>/dev/null)" || return 1
  case "$now" in ''|*[!0-9]*) return 1;; esac
  ttl=$((SCHEDULE_INTERVAL_MINUTES * 60 * 9))
  [ "$ttl" -ge 600 ] || ttl=600
  fingerprint="$({ _ReadWANRulelist_; cat "${RG_MONITOR_CHECKS:-$CHECKS}"; printf '%s\n' "$pool"; } | _SHA256Digest_ 2>/dev/null)" || return 1
  case "$fingerprint" in ''|*[!0-9a-f]*) return 1;; esac
  previous="$RUNTIME/member-history-old-$$"
  : > "$previous" || return 1
  if [ -f "$MEMBER_HISTORY" ] && [ ! -L "$MEMBER_HISTORY" ] &&
     [ "$(sed -n '1p' "$MEMBER_HISTORY")" = "#scope=$fingerprint" ]; then
    last="$(sed -n '2s/^#observed_at=//p' "$MEMBER_HISTORY")"
    case "$last" in ''|*[!0-9]*) last=0;; esac
    if [ "$now" -ge "$last" ] && [ $((now-last)) -le "$ttl" ]; then
      sed '1,2d' "$MEMBER_HISTORY" > "$previous" || return 1
    fi
  fi
  for source in "$first" "$second"; do
    [ -n "$source" ] || continue
    [ -f "$source" ] && [ ! -L "$source" ] || { rm -f "$previous"; return 1; }
    next="$RUNTIME/member-history-next-$$"
    awk -F'|' '
      FILENAME==ARGV[1] {if ($1 ~ /^wan[0-9]+$/ && $2 ~ /^[PFU]+$/ && length($2)<=6) h[$1]=$2; next}
      {
        if (NF!=2 || $1 !~ /^wan[0-9]+$/ || seen[$1]++) {bad=1; next}
        if ($2=="PASS") x="P"
        else if ($2=="FAIL") x="F"
        else if ($2=="INCONCLUSIVE") x="U"
        else {bad=1; next}
        v=h[$1] x
        if (length(v)>6) v=substr(v,length(v)-5)
        print $1 "|" v
        n++
      }
      END {if (bad || n==0) exit 1}
    ' "$previous" "$source" > "$next" || {
      rm -f "$previous" "$next"; return 1;
    }
    mv "$next" "$previous" || { rm -f "$previous" "$next"; return 1; }
  done
  step="$MEMBER_HISTORY.new.$$"
  { printf '#scope=%s\n#observed_at=%s\n' "$fingerprint" "$now"; cat "$previous"; } > "$step" || {
    rm -f "$previous" "$step"; return 1;
  }
  [ ! -L "$MEMBER_HISTORY" ] && mv "$step" "$MEMBER_HISTORY" || {
    rm -f "$previous" "$step"; return 1;
  }
  rm -f "$previous"
  return 0
}

# A flapping member needs at least three failed observations in the latest
# six AND a failure in this cycle. Transient F/P is retained as suspicion;
# it is not immediate permission to change the WAN. Must still have PASS/PASS
# survivor or a separately verified alternative.
_HasIntermittentFailureEvidence_() {
  local history
  history="$1"
  [ -f "$history" ] && [ ! -L "$history" ] || return 1
  awk -F'|' 'NR>2 && NF==2 && $1 ~ /^wan[0-9]+$/ {
    n=split($2,x,""); f=0
    for(i=1;i<=n;i++) if(x[i]=="F") f++
    if (f>=3) found=1
  } END {exit found?0:1}' "$history"
}

# Classify each WAN member across independent observations. Exclude a member
# that failed both current checks OR has at least three failures in its latest
# six observations with a failure in this cycle. Keep other changing members,
# but NEVER count them as verified healthy; at least one PASS/PASS must remain.
# No malformed/inconclusive, unexpected, duplicated or reordered member may be
# used to authorize a WAN write. Output IDs are in original member order.
# Returns: 0=excludable subset, 1=no confirmed failures, 2=unsafe policy/data,
#          3=all members confirmed failed (eligible for alternate evaluation),
#          4=no independently confirmed healthy survivor.
_PlanConfirmedWANExclusion_() {
  local rc
  : > "$3" || return 2
  awk -F'|' -v history="${4:-/dev/null}" '
    BEGIN {
      while ((getline entry < history)>0) {
        if (entry ~ /^#/) continue
        split(entry, fields, "|")
        if (fields[1] ~ /^wan[0-9]+$/ && fields[2] ~ /^[PFU]+$/ && length(fields[2])<=6) {
          h[fields[1]]=fields[2]
        }
      }
      close(history)
    }
    NR==FNR {
      if (NF!=2 || $1 !~ /^wan[0-9]+$/ || seen_first[$1]++ ||
          ($2!="PASS" && $2!="FAIL" && $2!="INCONCLUSIVE")) bad=1
      first[$1]=$2; order[FNR]=$1; n++
      next
    }
    {
      if (NF!=2 || $1 !~ /^wan[0-9]+$/ || seen_second[$1]++ ||
          ($2!="PASS" && $2!="FAIL" && $2!="INCONCLUSIVE") ||
          order[FNR]!=$1) bad=1
      second[$1]=$2; m++
    }
    END {
      if (bad || !n || n!=m) exit 2
      for (i=1;i<=n;i++) {
        id=order[i]
        if (first[id]=="INCONCLUSIVE" || second[id]=="INCONCLUSIVE") exit 2
      }
      for (i=1;i<=n;i++) {
        id=order[i]
        flaps=0; for (j=1;j<=length(h[id]);j++) if (substr(h[id],j,1)=="F") flaps++
        if ((first[id]=="FAIL" && second[id]=="FAIL") ||
            (flaps>=3 && (first[id]=="FAIL" || second[id]=="FAIL"))) {
          failed++; continue
        }
        if (first[id]=="PASS" && second[id]=="PASS") healthy++
        else changing++
        print id
      }
      if (!failed) exit 1
      if (!healthy && !changing) exit 3
      if (!healthy) exit 4
      exit 0
    }' "$1" "$2" > "$3"
  rc=$?
  [ "$rc" -eq 0 ] || : > "$3"
  return "$rc"
}

# Independent resolvers sharing a TLS identity and port form one backup pool.
_PrepareResolverPools_() {
  local tmp
  tmp="$POOLS.new.$$"
  printf '%s\n' 'preferred|all enrolled WAN servers|-' > "$tmp"
  awk -F'|' '
    $1 ~ /^wan[0-9]+$/ {
      count++
      key=$3"|"$4
      if (!wanseen[key]++) {wn++; wan_tls[wn]=$3; wan_port[wn]=$4}
    }
    END {
      if (wn > 1) for(i=1;i<=wn;i++)
        print "wanpool" i "|" wan_tls[i] "|" wan_port[i]
    }
  ' "$PROVIDERS" >> "$tmp"
  awk -F'|' '
    $1 !~ /^wan[0-9]+$/ && NF==4 {
      key=$3"|"$4
      if (!seen[key]++) {n++; print "backup" n "|" $3 "|" $4}
    }
  ' "$PROVIDERS" >> "$tmp"
  mv "$tmp" "$POOLS"
}

_GetPoolMembers_() {
  local pool tls tport
  pool="$1"
  if [ "$pool" = preferred ]; then
    awk -F'|' '$1 ~ /^wan[0-9]+$/ {print}' "$PROVIDERS"
    return
  fi
  case "$pool" in
    filtered1|filtered2)
      local filtered parsed
      filtered="$(_GetFilteredRulelist_ "$pool")" || return 1
      parsed="$RUNTIME/filtered-members-$$"
      printf '%s\n' "$filtered" | _ParseDNSRulelist_ > "$parsed" || return 1
      awk -F'|' 'NR==FNR {wanted[tolower($1 "|" $3 "|" $2)]++; next}
        $1 ~ /^wan[0-9]+$/ {
          k=tolower($2 "|" $3 "|" $4)
          if (wanted[k]>0) {print; wanted[k]--}
        }' "$parsed" "$PROVIDERS"
      rm -f "$parsed"
      return 0 ;;
  esac
  tls="$(awk -F'|' -v p="$pool" '$1==p {print $2; exit}' "$POOLS")"
  tport="$(awk -F'|' -v p="$pool" '$1==p {print $3; exit}' "$POOLS")"
  [ -n "$tls" ] || return 1
  case "$pool" in
    wanpool*) awk -F'|' -v h="$tls" -v p="$tport" '$1 ~ /^wan[0-9]+$/ && $3==h && $4==p {print}' "$PROVIDERS" ;;
    backup*) awk -F'|' -v h="$tls" -v p="$tport" '$1 !~ /^wan[0-9]+$/ && $3==h && $4==p {print}' "$PROVIDERS" ;;
    *) return 1;;
  esac
}

_ProbeResolverPool_() {
  local pool members id ip tls tport extra outcome rc qname qtype rcode answers expected
  pool="$1"; members="$RUNTIME/pool-members-$$"
  _GetPoolMembers_ "$pool" > "$members" || return 1
  [ -s "$members" ] || { rm -f "$members"; return 1; }
  outcome=0
  while IFS='|' read -r id ip tls tport extra; do
    while IFS='|' read -r qname qtype rcode answers expected extra; do
      case "$qname" in ''|\#*) continue;; esac
      if _ProbeDNSRecord_ "$id" "$qname" "$qtype" "$rcode" "$answers" "$expected"; then :
      else
        rc=$?
        if [ "$rc" -eq 2 ]; then outcome=2
        elif [ "$outcome" -eq 0 ]; then outcome=1
        fi
      fi
    done < "${RG_MONITOR_CHECKS:-$CHECKS}"
  done < "$members"
  rm -f "$members"
  return "$outcome"
}

_BuildBackupRulelist_() {
  local pool parsed n id ip name tport extra members
  pool="$1"; [ "$pool" != preferred ] || { cat "$PREF_RULELIST"; return; }
  case "$pool" in
    filtered1|filtered2) _GetFilteredRulelist_ "$pool"; return $? ;;
    wanpool[0-9]*)
      # A WAN-derived provider group is made of entries from the user's
      # original rulelist; preserve their exact optional TLS-port/pin fields.
      members="$RUNTIME/wanpool-target-$$"
      _GetPoolMembers_ "$pool" | awk -F'|' '{print $1}' > "$members" || return 1
      [ -s "$members" ] || { rm -f "$members"; return 1; }
      _BuildFilteredRulelistFromMembers_ "$members"; n=$?
      rm -f "$members"
      return "$n" ;;
  esac
  parsed="$RUNTIME/preferred-parsed-$$"
  _ParseDNSRulelist_ < "$PREF_RULELIST" > "$parsed" || return 1
  n="$(awk -F'|' 'NR==1 {print $5}' "$parsed")"
  rm -f "$parsed"
  [ "$n" = 3 ] || [ "$n" = 4 ] || return 1
  members="$RUNTIME/build-pool-$$"
  _GetPoolMembers_ "$pool" > "$members" || return 1
  [ -s "$members" ] || { rm -f "$members"; return 1; }
  while IFS='|' read -r id ip name tport extra; do
    _IsValidIP_ "$ip" && _IsValidTLSPort_ "$tport" && _IsValidDomain_ "$name" || return 1
    if [ "$n" = 4 ]; then printf '<%s>%s>%s>' "$ip" "$tport" "$name"
    else printf '<%s>%s>%s' "$ip" "$tport" "$name"; fi
  done < "$members"
  rm -f "$members"
  printf '\n'
}

# Detect other administrators or firmware processes modifying the WAN list.
_GetActiveWANPool_() {
  local raw current
  raw="$(_ReadWANRulelist_)"
  [ -r "$PREF_RULELIST" ] || return 1
  if [ "$raw" = "$(cat "$PREF_RULELIST")" ]; then
    _Say_ preferred; return 0
  fi
  if [ -r "$ACTIVE_POOL" ] && [ -r "$ACTIVE_RULELIST" ] &&
     [ "$raw" = "$(cat "$ACTIVE_RULELIST")" ]; then
    current="$(cat "$ACTIVE_POOL")"
    _GetPoolMembers_ "$current" >/dev/null || return 1
    _Say_ "$current"; return 0
  fi
  return 1
}

_VerifyLiveEndpoints_() {
  local pool parsed desired live
  pool="$1"; parsed="$RUNTIME/verify-rulelist-$$"
  desired="$RUNTIME/verify-desired-$$"; live="$RUNTIME/verify-live-$$"
  if [ "$pool" = preferred ]; then
    _ParseDNSRulelist_ < "$PREF_RULELIST" > "$parsed" || return 1
  else
    _BuildBackupRulelist_ "$pool" | _ParseDNSRulelist_ > "$parsed" || return 1
  fi
  awk -F'|' '{print tolower($1)"|"$2"|"tolower($3)}' "$parsed" > "$desired"
  _ParseWANUpstreams_ | awk -F'|' '{print tolower($1)"|"$3"|"tolower($2)}' > "$live" || return 1
  if ! cmp -s "$desired" "$live"; then
    rm -f "$parsed" "$desired" "$live"; return 1
  fi
  rm -f "$parsed" "$desired" "$live"
  _IsStrictProductionDoT_
}

# Restart/readiness is NOT a health-policy decision. Individual upstream
# SERVFAIL, wrong A/AAAA, or timeouts belong to per-resolver monitoring.
# Require consistent live NVRAM/Stubby identities and responding local services,
# but do not demand a perfect DNS answer from upstream resolvers.
_WaitForProductionPool_() {
  local pool attempt mode success_output
  pool="$1"; mode="${2:-transaction}"; success_output="${3:-verbose}"; attempt=1
  case "$mode" in transaction|monitoring) :;; *) return 1;; esac
  while [ "$attempt" -le 6 ]; do
    if _VerifyLiveEndpoints_ "$pool" &&
       _StubbyDaemonRunning_ &&
       _DNSMasqDaemonRunning_ &&
       _VerifyLANForwardingConfig_ &&
       { [ "$mode" = monitoring ] || _VerifyTransactionForwardingResponses_; }; then
      if [ "$success_output" != quiet ]; then
        if [ "$mode" = monitoring ]; then
          _Say_ "Production Strict DoT service/configuration verified for $pool; monitoring can diagnose unhealthy upstreams."
        else
          _Say_ "Production Strict DoT listeners and LAN forwarding verified for $pool (attempt $attempt; upstream answers evaluated separately)."
        fi
      fi
      return 0
    fi
    [ "$attempt" -lt 6 ] || break
    sleep 1
    attempt=$((attempt+1))
  done
  _Fail_ "Production Strict DoT service/forwarding unavailable for $pool after 6 checks (independent of upstream health)"
  return 1
}

_DNSMasqDaemonRunning_() {
  local dnsmasq_pids
  dnsmasq_pids="$(pidof dnsmasq 2>/dev/null)" || {
    _Say_ 'PRODUCTION NOT READY: DNSMasq daemon PID not found'; return 1;
  }
  [ -n "$dnsmasq_pids" ] || return 1
  return 0
}
_StubbyDaemonRunning_() {
  # Some supported ASUS firmware shells do not provide the `command` builtin,
  # even though BusyBox pidof works. Query pidof directly, fail closed on
  # command error/no process, and require a nonempty reported PID list.
  local stubby_pids
  stubby_pids="$(pidof stubby 2>/dev/null)" || {
    _Say_ 'PRODUCTION NOT READY: pidof could not find a Stubby daemon'
    return 1
  }
  [ -n "$stubby_pids" ] || {
    _Say_ 'PRODUCTION NOT READY: pidof returned no Stubby PID'
    return 1
  }
  return 0
}

# A second asynchronous firmware restart request is warranted only after the
# first has had an entire bounded readiness window to settle. Never start
# Stubby outside Merlin's service manager or change DNS Privacy to plaintext.
_RestartAndVerifyProductionPool_() {
  local pool
  pool="$1"
  if ! service restart_stubby; then
    _LogEvent_ warning "DNS RECOVERY: initial firmware restart_stubby request reported failure ($pool)"
  fi
  if _WaitForProductionPool_ "$pool"; then return 0; fi
  _LogEvent_ warning "DNS RECOVERY: $pool not operational after first restart; requesting one bounded retry"
  if ! service restart_stubby; then
    _LogEvent_ warning "DNS RECOVERY: retry restart_stubby request reported failure ($pool)"
  fi
  if _WaitForProductionPool_ "$pool"; then return 0; fi
  _LogEvent_ err "DNS RECOVERY FAILED: $pool unavailable after two restart attempts; no plaintext fallback"
  return 1
}

_MarkDNSRecoveryHold_() {
  local staged
  [ ! -L "$RECOVERY_HOLD" ] || { _Fail_ 'Unsafe recovery-attention symlink'; return 1; }
  staged="$RECOVERY_HOLD.new.$$"
  (umask 077; printf '%s\n' "$1" > "$staged") && mv "$staged" "$RECOVERY_HOLD" || {
    rm -f "$staged"; return 1;
  }
}

# Unbound Manager path hints are read-only. Presence/configuration is not
# proof of a live LAN DNS query, and never authorizes DNS switching.
# Resolve Unbound includes in place. Never execute configuration content.
# Bound the number, depth and total size of files read from the router.
unbound_expand() {
  local file depth line trimmed path child matched bytes
  file=$1;depth=$2
  [ "$depth" -le 8 ] && [ -f "$file" ] && [ ! -L "$file" ] && [ -r "$file" ] || return 1
  case "|$RG_UNBOUND_SEEN|" in *"|$file|"*) return 1 ;; esac
  RG_UNBOUND_SEEN="$RG_UNBOUND_SEEN|$file"
  RG_UNBOUND_FILES=$((RG_UNBOUND_FILES + 1))
  [ "$RG_UNBOUND_FILES" -le 32 ] || return 1
  bytes=$(wc -c < "$file") || return 1
  RG_UNBOUND_BYTES=$((RG_UNBOUND_BYTES + bytes))
  [ "$RG_UNBOUND_BYTES" -le 1048576 ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    trimmed=${line#"${line%%[![:space:]]*}"}
    case "$trimmed" in
      include:*|include-toplevel:*)
        case "$trimmed" in include-toplevel:*) printf 'RG-TOP-RESET:\n' ;; esac
        path=${trimmed#*:};path=${path%%#*}
        path=$(printf '%s' "$path" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        case "$path" in
          \"*\") path=${path#\"};path=${path%\"} ;;
          \'*\') path=${path#\'};path=${path%\'} ;;
        esac
        # Absolute paths and simple globs only. Ambiguous paths fail closed.
        case "$path" in /*) : ;; *) return 1 ;; esac
        case "$path" in *..*|*[!A-Za-z0-9_./*-]*) return 1 ;; esac
        matched=0
        for child in $path; do
          [ -f "$child" ] || return 1
          unbound_expand "$child" "$((depth + 1))" || return 1
          matched=1
        done
        [ "$matched" -eq 1 ] || return 1
        ;;
      *) printf '%s\n' "$line" ;;
    esac
  done < "$file"
}
unbound_path() {
  local config main marker present running port route upstream expanded
  config=${RG_WEBUI_UNBOUND_CONFIG:-/opt/var/lib/unbound/unbound.conf}
  marker=${RG_WEBUI_UNBOUND_MARKER:-/jffs/addons/unbound/unbound.postconf}
  main=${RG_WEBUI_DNSMASQ_MAIN:-$DNSMASQ_MAIN}
  present=false;running=false;port=unknown;route=none;upstream=unknown
  if { [ -f "$config" ] && [ ! -L "$config" ]; } ||
     { [ -f "$marker" ] && [ ! -L "$marker" ]; }; then
    present=true
  fi
  if pidof unbound >/dev/null 2>&1; then
    present=true;running=true
  fi
  if [ -f "$config" ] && [ ! -L "$config" ] && [ -r "$config" ]; then
    port=$(LC_ALL=C awk '
      /^[[:space:]]*#/ {next}
      { line=$0; sub(/[[:space:]]+#.*$/, "", line)
        if (line ~ /^[[:space:]]*port:[[:space:]]*[0-9]+[[:space:]]*$/) {
          sub(/^.*port:[[:space:]]*/, "", line)
          sub(/[[:space:]]*$/, "", line)
          if (line=="53" || line=="53535") {print line; exit}
        }
      }
    ' "$config")
    [ -n "$port" ] || port=unknown
    RG_UNBOUND_SEEN='';RG_UNBOUND_FILES=0;RG_UNBOUND_BYTES=0
    if expanded=$(unbound_expand "$config" 0); then
      upstream=$(printf '%s\n' "$expanded" | LC_ALL=C awk '
        function finish_zone() {
          if (zone && root) {
            roots++
            if (addresses + hosts > 0) configured++
            # Every root forwarding destination must be a known local Stubby
            # listener. Unbound Manager may configure both IPv4 and IPv6.
            if (addresses > 0 && stubby == addresses && hosts == 0 && !fallback) verified++
          }
          zone=0;root=0;addresses=0;stubby=0;hosts=0;fallback=0
        }
        /^[[:space:]]*#/ {next}
        {
          line=$0;sub(/[[:space:]]+#.*$/, "", line)
          # Unbound Manager writes "forward-zone:#Stubby" (marker attached
          # directly to the colon), not only "forward-zone:".
          if (line ~ /^forward-zone:[[:space:]]*(#.*)?$/) {finish_zone();zones++;zone=1;next}
          # Unbound Manager emits unindented name/forward-addr lines.
          # These are zone members, not new top-level configuration blocks.
          if (line ~ /^[^[:space:]]/ && zone &&
              line !~ /^(name|forward-addr|forward-host|forward-first):/) finish_zone()
          if (!zone) next
          if (line ~ /^[[:space:]]*name:[[:space:]]*/) {
            name=line;sub(/^[[:space:]]*name:[[:space:]]*/, "", name)
            sub(/[[:space:]]*$/, "", name)
            if (name=="\".\"" || name=="." || name=="'.'") root=1
          }
          if (line ~ /^[[:space:]]*forward-addr:[[:space:]]*/) {
            addr=line;sub(/^[[:space:]]*forward-addr:[[:space:]]*/, "", addr)
            sub(/[[:space:]]*$/, "", addr)
            addresses++
            # Both loopback listeners are used by Unbound Manager
            # Integrate with Stubby option on supported routers.
            if (addr=="127.0.1.1@53" || addr=="0::1@5453") stubby++
          }
          if (line ~ /^[[:space:]]*forward-host:[[:space:]]*/) hosts++
          if (line ~ /^[[:space:]]*forward-first:[[:space:]]*yes[[:space:]]*$/) fallback=1
        }
        END {
          finish_zone()
          if (roots==0) print "recursive"
          else if (roots==1 && verified==1 && zones==1) print "stubby"
          else if (roots==1 && configured==1 && zones==1) print "other"
          else print "unknown"
        }
      ')
    else
      upstream=unknown
    fi
  fi
  # These describe DNSMasq / Unbound configuration, not verified traffic.
  if [ -f "$main" ] && [ ! -L "$main" ] && [ -r "$main" ]; then
    if grep -Eq '^[[:space:]]*server=127\.0\.0\.1#53535[[:space:]]*$' "$main"; then
      route=dnsmasq
    elif [ "$port" = 53 ] &&
         grep -Eq '^[[:space:]]*port=0[[:space:]]*$' "$main"; then
      route=direct
    fi
  fi
  printf '%s|%s|%s|%s|%s\n' "$present" "$running" "$port" "$route" "$upstream"
}

# Treat recursive Unbound as monitoring-only. This inspects configuration,
# never modifies Unbound or tests client DNS traffic.
_RecursiveUnboundProduction_() {
  local info present running port route upstream
  info="$(unbound_path)" || return 1
  IFS='|' read -r present running port route upstream <<EOF_RG_UNBOUND_MODE
$info
EOF_RG_UNBOUND_MODE
  [ "$present" = true ] || return 1
  case "$route:$upstream" in
    dnsmasq:recursive|direct:recursive) return 0 ;;
  esac
  return 1
}

# Stubby forwarding through Unbound is eligible for switching only when
# Unbound Manager's complete effective root forwarding configuration has been
# identified, its listener port is expected, and both daemons are running.
# A mere #Stubby edit marker must never authorize WAN writes.
_UnboundStubbyProduction_() {
  local info present running port route upstream
  info="$(unbound_path)" || return 1
  IFS='|' read -r present running port route upstream <<EOF_RG_UNBOUND_STUBBY
$info
EOF_RG_UNBOUND_STUBBY
  [ "$present" = true ] && [ "$running" = true ] &&
    [ "$port" = 53535 ] && [ "$route" = dnsmasq ] &&
    [ "$upstream" = stubby ]
}

# Diversion includes are not WAN DNS upstreams. At switch authorization and
# before a WAN write, validate their *contents* rather than trusting a path.
# Never call this from the once-per-minute dashboard publisher.
_VerifyDiversionDNSMasqInclude_() {
  local kind file bytes before after invalid_line
  kind="$1"
  case "$kind" in
    allowlist|blockinglist|denylist) : ;;
    *) return 1 ;;
  esac
  file="/opt/share/diversion/list/$kind.conf"
  if [ ! -f "$file" ] || [ -L "$file" ] || [ ! -r "$file" ]; then
    _Say_ "LAN DNS NOT READY: Diversion $kind include is missing or unsafe"
    return 1
  fi
  bytes=$(wc -c < "$file" 2>/dev/null) || return 1
  case "$bytes" in ''|*[!0-9]*) return 1 ;; esac
  if [ "$bytes" -gt 67108864 ]; then
    _Say_ "LAN DNS NOT READY: Diversion $kind include exceeds safety size limit"
    return 1
  fi
  # Protect the authorization decision from a file being rewritten while it
  # is inspected. The same full check runs again before a managed WAN switch.
  before=$(_SHA256Digest_ "$file" 2>/dev/null) || {
    _Say_ "LAN DNS NOT READY: cannot fingerprint Diversion $kind include"
    return 1
  }
  # Stream large local-only blocklists; do not materialize their contents in
  # shell memory. Each include has one narrowly defined directive family.
  # Unexpected routing, executable includes, DNS overrides or malformed names
  # fail closed with a line number, never the contents of a blocking entry.
  if ! invalid_line=$(LC_ALL=C awk -v kind="$kind" '
    {
      line=$0
      sub(/^[[:space:]]+/, "", line)
      sub(/[[:space:]]+$/, "", line)
      if (line=="" || substr(line,1,1)=="#") next
      if (length(line)>4096) {print NR; exit 1}
      if (kind=="allowlist") {
        if (substr(line,1,8)!="server=/") {print NR; exit 1}
        entry=substr(line,9)
        if (length(entry)<4 || substr(entry,length(entry)-1)!="/#") {print NR; exit 1}
        domain=substr(entry,1,length(entry)-2)
      } else {
        if (substr(line,1,7)!="local=/") {print NR; exit 1}
        entry=substr(line,8)
        if (length(entry)<2 || substr(entry,length(entry))!="/") {print NR; exit 1}
        domain=substr(entry,1,length(entry)-1)
      }
      # Simple DNS names only. Blocked/local-only zones can be single-label;
      # server=/name/# still uses the configured default rather than a new IP.
      if (length(domain)>253 || domain !~ /^[A-Za-z0-9-]+([.][A-Za-z0-9-]+)*$/ ||
          domain ~ /[.][.]/) {print NR; exit 1}
    }
  ' "$file"); then
    case "$invalid_line" in ''|*[!0-9]*) invalid_line=unknown ;; esac
    _Say_ "LAN DNS NOT READY: Diversion $kind include has unsupported directive at line $invalid_line"
    return 1
  fi
  after=$(_SHA256Digest_ "$file" 2>/dev/null) || {
    _Say_ "LAN DNS NOT READY: cannot recheck Diversion $kind include"
    return 1
  }
  if [ "$before" != "$after" ]; then
    _Say_ "LAN DNS NOT READY: Diversion $kind include changed during verification"
    return 1
  fi
  return 0
}

# Unbound Manager supplies a single DNSMasq default forwarder. Domain-scoped
# IP exceptions are permitted; general includes are allowed ONLY for the
# three explicitly named Diversion files after their contents pass validation.
# The 'report' mode reads ONLY the main file, intentionally leaving exclusive
# path verification unproven when there are uninspected general includes.
_VerifyDNSMasqUnboundConfig_() {
  local records kind first second includes
  [ -f "$DNSMASQ_MAIN" ] && [ ! -L "$DNSMASQ_MAIN" ] &&
    [ -r "$DNSMASQ_MAIN" ] || return 1

  records="$(LC_ALL=C awk '
    {
      line=$0
      sub(/^[[:space:]]+/, "", line)
      sub(/[[:space:]]+#.*$/, "", line)
      sub(/[[:space:]]+$/, "", line)
      if (line=="" || substr(line,1,1)=="#") next
      if (line=="no-resolv") {no_resolv++; next}
      if (line=="server=127.0.0.1#53535") {forwarders++; next}
      if (substr(line,1,7)=="server=") {
        if (substr(line,1,8)!="server=/") {invalid=1; next}
        entry=substr(line,9)
        separator=index(entry,"/")
        if (separator<=1) {invalid=1; next}
        domain=substr(entry,1,separator-1)
        upstream=substr(entry,separator+1)
        if (upstream=="" || index(upstream,"/") || length(domain)>253 ||
            domain !~ /^[A-Za-z0-9-]+([.][A-Za-z0-9-]+)+$/) {
          invalid=1; next
        }
        print "scope|" domain "|" upstream
        next
      }
      if (substr(line,1,10)=="conf-file=") {
        path=substr(line,11)
        if (path=="/opt/share/diversion/list/allowlist.conf") name="allowlist"
        else if (path=="/opt/share/diversion/list/blockinglist.conf") name="blockinglist"
        else if (path=="/opt/share/diversion/list/denylist.conf") name="denylist"
        else {invalid=1; next}
        if (seen[name]++) {invalid=1; next}
        print "include|" name
        next
      }
      if (line ~ /^(servers-file=|resolv-file=|rev-server=|conf-dir=|conf-script=|port=0([[:space:]]|$))/) invalid=1
    }
    END {if (no_resolv!=1 || forwarders!=1 || invalid) exit 1}
  ' "$DNSMASQ_MAIN")" || {
    _Say_ 'LAN DNS NOT READY: DNSMasq has conflicting, ambiguous or missing forwarding rules'
    return 1
  }

  includes=0
  if [ -n "$records" ]; then
    while IFS='|' read -r kind first second; do
      case "$kind" in
        scope)
          if ! _IsValidIPv4_ "$second" && ! _IsValidIPv6_ "$second"; then
            _Say_ "LAN DNS NOT READY: invalid domain-scoped upstream for $first"
            return 1
          fi ;;
        include)
          includes=1
          if [ "${1:-}" != report ]; then
            _VerifyDiversionDNSMasqInclude_ "$first" || return 1
          fi ;;
        *) return 1 ;;
      esac
    done <<EOF_RG_DNSMASQ_RECORDS
$records
EOF_RG_DNSMASQ_RECORDS
  fi
  # A lightweight status snapshot must never claim that uninspected includes
  # have been verified. Authorization and actual switching do the full scan.
  if [ "${1:-}" = report ] && [ "$includes" -eq 1 ]; then
    return 1
  fi
  return 0
}

# Unbound can advertise an additional IPv6 local Stubby listener. A selected
# IPv6 loopback must respond as well; an unavailable listener fails closed.
_UnboundStubbyIPv6Configured_() {
  local config expanded
  config=${RG_WEBUI_UNBOUND_CONFIG:-/opt/var/lib/unbound/unbound.conf}
  RG_UNBOUND_SEEN='';RG_UNBOUND_FILES=0;RG_UNBOUND_BYTES=0
  expanded=$(unbound_expand "$config" 0) || return 2
  printf '%s\n' "$expanded" |
    grep -Eq '^[[:space:]]*forward-addr:[[:space:]]*0::1@5453([[:space:]]|$)'
}

_VerifyUnboundStubbyListeners_() {
  local ipv6_result
  _VerifyStubbyListenerResponse_ || return 1
  if _UnboundStubbyIPv6Configured_; then
    _VerifyLocalDNSResponse_ '::1' stubby-ipv6 5453 || return 1
  else
    ipv6_result=$?
    [ "$ipv6_result" -eq 1 ] || {
      _Say_ 'INFRASTRUCTURE NOT READY: Unbound forwarding includes unavailable configuration files'
      return 1
    }
  fi
  _VerifyLocalDNSResponse_ 127.0.0.1 unbound 53535
}

_CheckLiveSwitchSafety_() {
  _RequireGatewayRole_ || return 1
  if _RecursiveUnboundProduction_; then
    _Fail_ 'WAN failover disabled in recursive Unbound mode; use Unbound Manager Integrate with Stubby'
    return 1
  fi
  [ "$(_ReadNVRAM_ dnspriv_enable)" = 1 ] || { _Fail_ 'DNS Privacy disabled; refusing WAN switch'; return 1; }
  [ -r "$PREF_RULELIST" ] && [ -r "$PREF_PROVIDERS" ] || { _Fail_ 'No preferred snapshot; run enroll first'; return 1; }
  if ! _ValidatePreferredSnapshot_; then
    _Fail_ 'Preferred IPv4/IPv6 snapshot is incomplete; refusing WAN switch'
    return 1
  fi
  _IsStrictProductionDoT_ || { _Fail_ 'Production Stubby is not authenticated TLS-only'; return 1; }
  [ ! -e "$PREFERRED_SYNC" ] && [ ! -L "$PREFERRED_SYNC" ] || return 1
  _GetActiveWANPool_ >/dev/null || { _Fail_ 'WAN configuration changed outside ResolvGuard; refusing to overwrite'; return 1; }
  # Monitoring-only is allowed to inspect resolvers when local forwarding
  # cannot be proved. A managed WAN WRITE must never inherit that exemption.
  _StubbyDaemonRunning_ && _DNSMasqDaemonRunning_ &&
    _VerifyLANForwardingConfig_ || {
      _Fail_ 'WAN switch blocked: local Strict DoT/DNSMasq forwarding ownership unverified'; return 1;
    }
  # For an additional Unbound forwarding layer, authorization requires a
  # live listener and LAN response as well as configuration ownership.
  # The direct DNSMasq -> Stubby activation path is unchanged.
  if grep -Eq '^[[:space:]]*server=127\.0\.0\.1#53535[[:space:]]*$' "$DNSMASQ_MAIN"; then
    _VerifyLANForwarding_ || {
      _Fail_ 'WAN switch blocked: Unbound -> Stubby listeners or LAN DNS are not ready'
      return 1
    }
  fi
  return 0
}

_CheckAutomaticRecoveryAuthorization_() {
  [ -f "$SCHEDULE_MARKER" ] && [ ! -L "$SCHEDULE_MARKER" ] &&
    [ -f "$AUTO_FAILOVER_MARKER" ] && [ ! -L "$AUTO_FAILOVER_MARKER" ] || {
      # Scheduled monitoring reports this operating mode once per transition,
      # not on every unsuccessful resolver cycle.
      [ "${RG_HEALTH_RUN_MODE:-}" = scheduled ] ||
        _Say_ 'AUTOMATIC SWITCHING DISABLED: Monitoring Only; no WAN change.'
      return 1
    }
}

_CheckAutomaticFailoverAuthorization_() {
  _CheckAutomaticRecoveryAuthorization_ || return 1
  if _RecursiveUnboundProduction_; then
    [ "${RG_HEALTH_RUN_MODE:-}" = scheduled ] ||
      _Say_ 'AUTOMATIC SWITCHING DISABLED: recursive Unbound uses Monitoring Only.'
    return 1
  fi
  _CheckPolicyAuthorization_
}

# Transport-level local DNS response, not an upstream policy decision.
# SERVFAIL/NXDOMAIN/NOERROR can all be legitimate from an alive listener.
# Unexpected/malformed data, dig failures or missing QR header fail closed.
_VerifyLocalDNSResponse_() {
  local server tag port out got count flags
  server="$1"; tag="$2"; port="${3:-}"
  out="$RUNTIME/infra-$tag-$$"
  # Query the DNS root (.) for NS records instead of generating arbitrary
  # subdomains beneath example.com. This only verifies a well-formed local
  # listener response; authenticated upstream health is checked separately.
  # Cached root NS data is acceptable for this local-listener readiness test.
  set -- "@$server"
  [ -z "$port" ] || set -- "$@" -p "$port"
  if ! "$DIG" "$@" . NS +time="$TIMEOUT_SECONDS" +tries=1 +noall +comments +answer +authority > "$out" 2>&1; then
    _Say_ "INFRASTRUCTURE NOT READY: $tag listener did not answer"
    rm -f "$out"; return 1
  fi
  got="$(sed -n 's/.*status: \([A-Z][A-Z0-9_]*\),.*/\1/p' "$out" | head -n 1)"
  count="$(awk '/^;; flags:/ {for(i=1;i<=NF;i++) if($i=="ANSWER:") {gsub(/,/,"",$(i+1));print $(i+1);exit}}' "$out")"
  flags="$(sed -n '/^;; flags:/p' "$out" | head -n 1)"
  case "$got" in NOERROR|NXDOMAIN|SERVFAIL|REFUSED|FORMERR|NOTIMP) :;;
    *) _Say_ "INFRASTRUCTURE NOT READY: $tag returned malformed DNS status"; rm -f "$out"; return 1;;
  esac
  case "$count" in ''|*[!0-9]*) rm -f "$out"; return 1;; esac
  printf '%s\n' "$flags" | grep -Eq '^;; flags:.*(^|[[:space:]])qr([[:space:];])' || {
    rm -f "$out"; return 1;
  }
  # DNSMasq REFUSED (notably EDE 14 Not Ready) is a local forwarding
  # rejection, not merely a SERVFAIL returned by a failing remote resolver.
  if [ "$tag" = lan ] && grep -Ei 'EDE:.*(14|Not Ready)' "$out" >/dev/null 2>&1; then
    _Say_ 'INFRASTRUCTURE NOT READY: LAN DNSMasq reports upstream not ready'
    rm -f "$out"; return 1
  fi
  # SERVFAIL, missing/wrong A/AAAA records and negative responses are
  # monitored separately on *authenticated per-endpoint* probes.
  rm -f "$out"
  return 0
}

_VerifyStubbyListenerResponse_() {
  _VerifyLocalDNSResponse_ 127.0.1.1 stubby
}

# Validate the complete upstream file before trusting the router's LAN DNS path.
# An unqualified server= line MUST point at the local production Stubby
# listener. Domain-scoped exceptions can coexist, but are not a plaintext
# fallback for ordinary DNS queries: DNSMasq uses them for matching names only.
#
# Return the explicit domain exceptions as "domain|server" records so the
# caller can validate their IP addresses and disclose the bypass to the user.
_ScanDNSMasqUpstreamFile_() {
  awk '
    function trim_whitespace(value) {
      sub(/^[[:space:]]+/, "", value)
      sub(/[[:space:]]+$/, "", value)
      return value
    }

    /^[[:space:]]*#/ || /^[[:space:]]*$/ {
      next
    }

    {
      line = trim_whitespace($0)

      # A DNSMasq #port is not a comment. Only strip # preceded by space.
      sub(/[[:space:]]+#.*$/, "", line)
      line = trim_whitespace(line)

      if (line == "server=127.0.1.1" ||
          line == "server=127.0.1.1#53") {
        default_servers++
        next
      }

      # BusyBox awk treats a slash inside a bracket expression in a regex
      # literal as the end of the regex on some firmware builds. Parse the
      # DNSMasq domain delimiter as plain text instead of matching [^/].
      if (substr(line, 1, 8) == "server=/") {
        scoped_entry = substr(line, 9)
        separator = index(scoped_entry, "/")

        if (separator <= 1) {
          invalid = 1
          next
        }

        domain = substr(scoped_entry, 1, separator - 1)
        destination = substr(scoped_entry, separator + 1)

        if (destination == "" || index(destination, "/") != 0) {
          invalid = 1
          next
        }

        sub(/\.$/, "", domain)

        # Reject root, wildcard, single-label and other overly broad scopes.
        if (domain !~ /^[A-Za-z0-9-]+([.][A-Za-z0-9-]+)+$/ ||
            domain ~ /[.][.]/) {
          invalid = 1
          next
        }

        printf "%s|%s\n", domain, destination
        next
      }

      # Reject all other directives, particularly generic plaintext servers.
      invalid = 1
    }

    END {
      if (default_servers < 1 || invalid) {
        exit 1
      }
    }
  ' "$DNSMASQ_SERVERS"
}

_ValidateDNSMasqUpstreamFile_() {
  local domain_exceptions domain server

  if ! domain_exceptions="$(_ScanDNSMasqUpstreamFile_)"; then
    _Say_ 'LAN DNS NOT READY: invalid DNSMasq upstream or missing Stubby default'
    return 1
  fi

  # A split-DNS exception has a domain scope, but routes that domain outside
  # production DoT. Accept only literal IP endpoints and disclose the scope.
  if [ -n "$domain_exceptions" ]; then
    while IFS='|' read -r domain server; do
      if ! _IsValidIPv4_ "$server" && ! _IsValidIPv6_ "$server"; then
        _Say_ "LAN DNS NOT READY: invalid domain-scoped DNS upstream for $domain"
        return 1
      fi
    done <<EOF_DNSMASQ_SCOPED_SERVERS
$domain_exceptions
EOF_DNSMASQ_SCOPED_SERVERS

    # Validate the exceptions here, but do not print an interactive notice.
    # This validation can run repeatedly while Stubby is starting and during
    # DNS restoration. Quick Setup displays a single, prominent disclosure
    # in the wizard before automatic-failover authorization is requested.
  fi

  return 0
}

# Disclose domain-specific plaintext DNS exceptions before asking the user to
# authorize automatic failover (either during Quick Setup or from the menu).
# Validation stays independent of presentation: this function makes no DNS or
# configuration changes, and pauses only for an interactive terminal.
_ShowDNSMasqScopedSetupWarning_() {
  local domain_exceptions domain upstream

  # On Unbound Manager's path, DNSMasq does not consume this direct-Stubby
  # servers file. Avoid disclosing stale, non-production exceptions.
  if [ -r "$DNSMASQ_MAIN" ] &&
     grep -Eq '^[[:space:]]*server=127\.0\.0\.1#53535[[:space:]]*$' "$DNSMASQ_MAIN"; then
    return 0
  fi

  # The wizard and its authorization helper may both call this routine.
  # A disclosure and acknowledgement are needed only once per invocation.
  if [ "${RG_SCOPED_WARNING_SHOWN:-0}" = 1 ]; then
    return 0
  fi

  if [ ! -r "$DNSMASQ_SERVERS" ]; then
    return 0
  fi

  # A malformed upstream file is reported by the normal readiness checks;
  # never describe an invalid configuration as successfully protected.
  if ! domain_exceptions="$(_ScanDNSMasqUpstreamFile_ 2>/dev/null)"; then
    return 0
  fi

  if [ -z "$domain_exceptions" ]; then
    return 0
  fi

  # Use the same literal-IP validation as the readiness check. The display
  # must not accidentally accept or endorse a malformed split-DNS exception.
  while IFS='|' read -r domain upstream; do
    if ! _IsValidIPv4_ "$upstream" && ! _IsValidIPv6_ "$upstream"; then
      return 0
    fi
  done <<EOF_DNSMASQ_WARNING_VALIDATE
$domain_exceptions
EOF_DNSMASQ_WARNING_VALIDATE

  RG_SCOPED_WARNING_SHOWN=1
  _SetMenuPalette_

  printf '\n%s' "$RG_RED"
  _Say_ '================================================================'
  _Say_ '  WARNING: DNS REQUESTS BYPASS STRICT DNS-OVER-TLS'
  _Say_ '================================================================'
  printf '%s' "$RG_RESET"

  _Say_ '  DNSMasq is configured to use Stubby by default, but these'
  _Say_ '  domain-specific exceptions use separate DNS servers:'
  _Say_ ''

  while IFS='|' read -r domain upstream; do
    printf '  %sDOMAIN:%s   %s\n' "$RG_RED" "$RG_RESET" "$domain"
    printf '  %sUPSTREAM:%s %s\n' "$RG_RED" "$RG_RESET" "$upstream"
  done <<EOF_DNSMASQ_WARNING_LIST
$domain_exceptions
EOF_DNSMASQ_WARNING_LIST

  printf '\n%s' "$RG_RED"
  _Say_ '  Matching queries bypass the default Stubby/Strict DoT path.'
  _Say_ '  ResolvGuard did not create or modify these DNSMasq rules.'
  _Say_ '================================================================'
  printf '%s' "$RG_RESET"

  # Do not consume stdin or block noninteractive scripted invocations.
  # Only an actual interactive SSH terminal needs acknowledgment.
  if [ -t 0 ] && [ -t 1 ]; then
    printf '\n%sPress <Enter> to acknowledge this DNS warning and continue...%s' \
      "$RG_RED" "$RG_RESET"
    IFS= read -r _rg_dns_warning_ack || :
    printf '\n'
  fi

  return 0
}

_VerifyLANForwardingConfig_() {
  local lan

  if [ "$(_ReadNVRAM_ dnspriv_enable)" != 1 ] ||
     [ "$(_ReadNVRAM_ dnspriv_profile)" != 1 ]; then
    _Say_ 'LAN DNS NOT READY: ASUS Strict DNS Privacy is not enabled'
    return 1
  fi

  if [ ! -f "$DNSMASQ_MAIN" ] || [ -L "$DNSMASQ_MAIN" ] ||
     [ ! -r "$DNSMASQ_MAIN" ]; then
    _Say_ "LAN DNS NOT READY: DNSMasq main configuration not readable: $DNSMASQ_MAIN"
    return 1
  fi

  if grep -Eq '^[[:space:]]*server=127\.0\.0\.1#53535[[:space:]]*$' "$DNSMASQ_MAIN"; then
    # Validate DNSMasq's exclusive Unbound default first, then the effective
    # Unbound root zone. Fail closed on recursion, forwarding elsewhere,
    # missing/unreadable include files or an unavailable Unbound daemon.
    _VerifyDNSMasqUnboundConfig_ "${1:-}" || return 1
    _UnboundStubbyProduction_ || {
      _Say_ 'LAN DNS NOT READY: active Unbound root forwarding to Stubby is unverified'
      return 1
    }
  else
    # Preserve the original direct DNSMasq -> Stubby safety gate.
    if [ ! -r "$DNSMASQ_SERVERS" ]; then
      _Say_ "LAN DNS NOT READY: DNSMasq upstream servers file not readable: $DNSMASQ_SERVERS"
      return 1
    fi
    _ValidateDNSMasqUpstreamFile_ || return 1
    if ! grep -Eq '^[[:space:]]*no-resolv[[:space:]]*$' "$DNSMASQ_MAIN" ||
       ! grep -Eq '^[[:space:]]*servers-file=/tmp/resolv\.dnsmasq[[:space:]]*$' "$DNSMASQ_MAIN"; then
      _Say_ 'LAN DNS NOT READY: DNSMasq does not declare its strict forwarding file'
      return 1
    fi
  fi

  lan="$(_ReadNVRAM_ lan_ipaddr)"
  if ! _IsValidIPv4_ "$lan"; then
    _Say_ 'LAN DNS NOT READY: LAN address invalid'
    return 1
  fi

  return 0
}

_VerifyLANForwarding_() {
  local lan
  _VerifyLANForwardingConfig_ || return 1
  if grep -Eq '^[[:space:]]*server=127\.0\.0\.1#53535[[:space:]]*$' "$DNSMASQ_MAIN"; then
    _UnboundStubbyProduction_ && _VerifyUnboundStubbyListeners_ || return 1
  fi
  lan="$(_ReadNVRAM_ lan_ipaddr)"
  _VerifyLocalDNSResponse_ "$lan" lan
}

# One local-readiness chain per transaction attempt. Unbound mode verifies
# both configured Stubby loopbacks, Unbound's real listener and LAN DNSMasq.
# Direct Stubby preserves the original Stubby + LAN probe sequence.
_VerifyTransactionForwardingResponses_() {
  if grep -Eq '^[[:space:]]*server=127\.0\.0\.1#53535[[:space:]]*$' "$DNSMASQ_MAIN"; then
    _VerifyLANForwarding_
  else
    _VerifyStubbyListenerResponse_ && _VerifyLANForwarding_
  fi
}

# Persist the complete switching intent before touching WAN NVRAM.
_WriteSwitchIntent_() {
  local from to previous desired staged
  from="$1"; to="$2"; previous="$3"; desired="$4"
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] || {
    _Fail_ 'Unresolved WAN transaction exists; review boot/recovery status'; return 1; }
  mkdir -p "$STATE_DIR" || return 1
  staged="$STATE_DIR/.transaction-$$"
  ( umask 077; mkdir "$staged" &&
    printf '%s\n' "$from" > "$staged/from-pool" &&
    printf '%s\n' "$to" > "$staged/to-pool" &&
    printf '%s\n' "$previous" > "$staged/from-rulelist" &&
    printf '%s\n' "$desired" > "$staged/to-rulelist" ) || {
      rm -rf "$staged"; return 1; }
  mv "$staged" "$PENDING_TRANSACTION" || { rm -rf "$staged"; return 1; }
}

_ClearSwitchIntent_() {
  [ ! -L "$PENDING_TRANSACTION" ] || return 1
  [ ! -e "$PENDING_TRANSACTION" ] || rm -rf "$PENDING_TRANSACTION"
}

# If failure rollback succeeded, remove intent; if it failed, retain evidence.
_RollbackDNSSwitch_() {
  local previous old
  previous="$1"; old="$2"
  if ! nvram set "dnspriv_rulelist=$previous"; then
    _MarkDNSRecoveryHold_ 'WAN rollback NVRAM restore failed; DNS availability unverified' || :
    _LogEvent_ err 'DNS ROLLBACK FAILED: WAN restore command failed; recovery transaction retained'
    _Fail_ 'WAN rollback command failed; keeping recovery transaction on disk'
    return 1
  fi
  if _RestartAndVerifyProductionPool_ "$old" &&
     [ "$(_ReadWANRulelist_)" = "$previous" ]; then
    # A partially persisted new-pool ownership marker must not survive a
    # verified rollback or cause the transaction journal to be discarded.
    if [ "$old" = preferred ]; then
      if [ -L "$ACTIVE_POOL" ] || [ -L "$ACTIVE_RULELIST" ] ||
         ! rm -f "$ACTIVE_POOL" "$ACTIVE_RULELIST"; then
        _MarkDNSRecoveryHold_ 'WAN restored but stale/unsafe managed ownership could not be cleared' || :
        return 1
      fi
    elif [ ! -f "$ACTIVE_POOL" ] || [ -L "$ACTIVE_POOL" ] ||
         [ ! -f "$ACTIVE_RULELIST" ] || [ -L "$ACTIVE_RULELIST" ] ||
         [ "$(cat "$ACTIVE_POOL")" != "$old" ] ||
         [ "$(cat "$ACTIVE_RULELIST")" != "$previous" ]; then
      _MarkDNSRecoveryHold_ 'WAN restored but prior managed ownership cannot be verified' || :
      return 1
    fi
    if ! _ClearSwitchIntent_; then
      _MarkDNSRecoveryHold_ 'WAN rollback operational but transaction journal could not be cleared' || :
      return 1
    fi
    _LogEvent_ warning "DNS ROLLBACK: restored and verified previous WAN pool $old and LAN DNS after failed switch"
    return 0
  fi
  _MarkDNSRecoveryHold_ 'WAN rollback could not verify Strict DoT and LAN DNS; transaction retained' || :
  _LogEvent_ err 'DNS ROLLBACK FAILED: operational DNS verification unsuccessful; transaction retained'
  _Fail_ 'WAN rollback not verified; transaction retained; automatic switching blocked'
  return 1
}

_SHA256Digest_() {
  local output digest input
  input=''
  if [ "$#" -eq 0 ]; then
    input="$RUNTIME/sha256-input.$$"
    if [ -e "$input" ] || [ -L "$input" ]; then
      _Fail_ "SHA-256 input path already exists: $input"
      return 1
    fi
    if ! (umask 077; set -C; cat > "$input"); then
      rm -f "$input"
      _Fail_ 'Cannot stage SHA-256 input in the runtime directory'
      return 1
    fi
    set -- "$input"
  fi

  digest=''
  if output="$(sha256sum "$@" 2>/dev/null)"; then
    digest="${output%% *}"
    case "$digest" in ''|*[!0-9a-fA-F]*) digest='' ;; esac
    [ "${#digest}" -eq 64 ] || digest=''
  fi
  if [ -z "$digest" ] && output="$(openssl dgst -sha256 "$@" 2>/dev/null)"; then
    digest="${output##* }"
    case "$digest" in ''|*[!0-9a-fA-F]*) digest='' ;; esac
    [ "${#digest}" -eq 64 ] || digest=''
  fi
  if [ -z "$digest" ] && output="$(busybox sha256sum "$@" 2>/dev/null)"; then
    digest="${output%% *}"
    case "$digest" in ''|*[!0-9a-fA-F]*) digest='' ;; esac
    [ "${#digest}" -eq 64 ] || digest=''
  fi

  if [ -n "$input" ] && ! rm -f "$input"; then
    _Fail_ 'Cannot remove temporary SHA-256 input'
    return 1
  fi
  if [ -z "$digest" ]; then
    _Fail_ 'SHA-256 calculation failed with all supported implementations'
    return 1
  fi
  printf '%s\n' "$digest" | LC_ALL=C tr 'A-F' 'a-f'
}

# Epoch detects a policy/config edit during a long DNS probe cycle. A changed
# policy must never authorize a WAN switch using pre-edit observations, even
# when the administrator approves the new policy before this cycle ends.
_GetMonitorPolicyEpoch_() {
  local file staged digest

  staged="$RUNTIME/monitor-policy-epoch-$$"
  if [ -e "$staged" ] || [ -L "$staged" ]; then
    return 1
  fi

  # The path label and raw content of each policy file contribute to the
  # fingerprint. Do not omit the file label or change their order.
  if ! (
    umask 077
    for file in "$CHECKS" "$EXTRA_PROVIDERS" "$SETTINGS" \
                "$PREF_RULELIST" "$PREF_PROVIDERS" "$POLICY_APPROVAL"; do
      if ! printf 'policy-file:%s\n' "$file"; then
        exit 1
      fi

      if [ -f "$file" ] && [ ! -L "$file" ]; then
        if ! cat "$file"; then
          exit 1
        fi
      else
        printf '%s\n' '(missing-or-unsafe)' || exit 1
      fi
    done
  ) > "$staged"; then
    rm -f "$staged"
    return 1
  fi

  if ! digest="$(_SHA256Digest_ "$staged")"; then
    rm -f "$staged"
    return 1
  fi

  rm -f "$staged" || return 1
  printf '%s\n' "$digest"
}

_GetPolicyFingerprint_() {
  local digest
  [ -r "$CHECKS" ] || { _Fail_ 'Cannot read DNS health checks for policy fingerprint'; return 1; }
  [ -r "$EXTRA_PROVIDERS" ] || { _Fail_ 'Cannot read backup provider settings for policy fingerprint'; return 1; }
  [ -s "$PREF_RULELIST" ] && [ ! -L "$PREF_RULELIST" ] || {
    _Fail_ 'Preferred WAN DNS snapshot missing, empty, or unsafe'; return 1;
  }
  [ -s "$PREF_PROVIDERS" ] && [ ! -L "$PREF_PROVIDERS" ] || {
    _Fail_ 'Preferred resolver identities missing or unsafe'; return 1; }
  digest="$({
    printf '%s\n' 'ResolvGuard-policy-v5:preferred-identities'
    cat "$PREF_PROVIDERS"
    printf '%s\n' 'ResolvGuard-policy-v5:checks'
    cat "$CHECKS"
    printf '%s\n' 'ResolvGuard-policy-v5:backup-providers'
    cat "$EXTRA_PROVIDERS"
    printf '%s\n' 'ResolvGuard-policy-v5:preferred-nvram'
    cat "$PREF_RULELIST"
    printf 'ResolvGuard-policy-v5:wan-config=%s\n' "$WAN_STUBBY_CONFIG"
    printf 'ResolvGuard-policy-v5:ca-file=%s\n' "$CA_FILE"
    printf 'ResolvGuard-policy-v5:timeout=%s\n' "$TIMEOUT_SECONDS"
    printf 'ResolvGuard-policy-v5:boot-warmup=%s\n' "$BOOT_MIN_UPTIME_SECONDS"
    printf 'ResolvGuard-policy-v5:failure-threshold=%s\n' "$FAIL_THRESHOLD"
    printf 'ResolvGuard-policy-v5:recovery-threshold=%s\n' "$RECOVERY_THRESHOLD"
    printf 'ResolvGuard-policy-v5:schedule-interval-minutes=%s\n' "$SCHEDULE_INTERVAL_MINUTES"
    printf 'ResolvGuard-policy-v5:fast-confirm-seconds=%s\n' "$FAST_CONFIRM_SECONDS"
  } | _SHA256Digest_)" || return 1
  printf '%s\n' "$digest"
}

_GetPolicyApprovalState_() {
  local record marker_hash current
  [ -f "$POLICY_APPROVAL" ] && [ ! -L "$POLICY_APPROVAL" ] || {
    _Say_ 'MISSING (policy approval not recorded)'; return 1; }
  record="$(cat "$POLICY_APPROVAL" 2>/dev/null)" || {
    _Say_ 'INVALID (cannot read approval record)'; return 1; }
  case "$record" in
    v5\|*) marker_hash="${record#v5|}" ;;
    *) _Say_ 'INVALID (approval record format)'; return 1 ;;
  esac
  case "$marker_hash" in
    ''|*[!0-9a-f]*) _Say_ 'INVALID (approval fingerprint)'; return 1 ;;
  esac
  [ "${#marker_hash}" -eq 64 ] || { _Say_ 'INVALID (approval fingerprint length)'; return 1; }
  current="$(_GetPolicyFingerprint_)" || {
    _Say_ 'BLOCKED (SHA256 or policy source unavailable)'; return 1; }
  [ "$current" = "$marker_hash" ] || {
    _Say_ 'CHANGED (approved policy/providers/settings no longer match)'; return 1; }
  _Say_ 'VALID (persistent until configuration change or explicit revocation)'
  return 0
}

_CheckPolicyAuthorization_() {
  local status
  if ! status="$(_GetPolicyApprovalState_)"; then
    _Say_ "POLICY SAFETY HOLD: $status; no automatic WAN switch."
    return 1
  fi
  return 0
}

_ShowPolicyStatus_() {
  local status
  status="$(_GetPolicyApprovalState_)" || :
  _Say_ "Policy switching approval: $status"
}

# Approval records administrator consent to a validated configuration; it is not
# a one-time claim that every upstream is healthy at this instant. Scheduled
# health checks must independently prove safe endpoints before any WAN write.
_ApprovePolicy_() (
  local fingerprint staged approval_prompt view count reviewed_fingerprint
  approval_prompt="${1:-Approve DNS policy?}"
  view="${2:-detail}"
  reviewed_fingerprint="${3:-}"
  if [ "$view" = web ]; then
    case "$reviewed_fingerprint" in ''|*[!0-9a-f]*)
      _Fail_ 'WebUI approval requires a reviewed SHA256 policy fingerprint'; return 1;; esac
    [ "${#reviewed_fingerprint}" -eq 64 ] || return 1
  fi
  RG_POLICY_CONFIG_HELD=0
  RG_POLICY_WAN_HELD=0
  RG_MAINTENANCE_PRIORITY_HELD=0
  # Install cleanup before waiting: a termination during the bounded wait
  # must not leave behind this policy operation's priority reservation.
  trap '_CleanupPolicyLocks_' EXIT
  trap 'exit 130' INT
  trap 'exit 143' HUP TERM
  _AcquireWANLockForPolicy_ || return 1
  _AcquireConfigLockForPolicy_ || return 1
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
    [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ] || {
    _Fail_ 'Unresolved WAN transaction or recovery hold; policy approval blocked'; return 1; }
  _SyncPreferredWANLocked_ || {
    _Fail_ 'Unable to verify current ASUS preferred DNS; policy approval blocked'; return 1; }
  _ValidateConfiguration_ >/dev/null || return 1
  _RequireProbeDependencies_ || return 1
  [ -r "$PREF_RULELIST" ] && [ -r "$PREF_PROVIDERS" ] &&
    [ ! -L "$PREF_RULELIST" ] && [ ! -L "$PREF_PROVIDERS" ] || {
    _Fail_ 'Preferred WAN enrollment missing or unsafe'; return 1; }
  [ "$(_ReadNVRAM_ dnspriv_enable)" = 1 ] &&
    [ "$(_ReadNVRAM_ dnspriv_profile)" = 1 ] &&
    _VerifyLiveEndpoints_ preferred || {
    _Fail_ 'Strict production DoT identities do not match preferred WAN DNS; approval blocked'; return 1; }
  [ "$(_GetActiveWANPool_ 2>/dev/null)" = preferred ] || {
    _Fail_ 'Policy review requires the verified preferred WAN pool'; return 1; }
  _PrepareResolverPools_ || return 1
  count="$(awk -F'|' '$1 ~ /^(backup|wanpool)[0-9]+$/ {n++} END{print n+0}' "$POOLS")"
  [ "$count" -gt 0 ] || {
    _Fail_ 'No alternate WAN-derived or independent backup pool configured; switching policy cannot be approved'; return 1; }
  fingerprint="$(_GetPolicyFingerprint_)" || {
    _Fail_ 'Unable to fingerprint the DNS policy'; return 1; }
  if [ "$view" = web ]; then
    # The browser explicitly reviewed THIS policy. Fail closed if even a single
    # resolver, threshold, health check, or integration setting has changed.
    [ "$fingerprint" = "$reviewed_fingerprint" ] || {
      _Fail_ 'Policy changed since the WebUI review; refresh and review again'; return 1; }
    if _RecursiveUnboundProduction_; then
      _Fail_ 'Automatic failover policy cannot be approved for recursive Unbound'; return 1
    fi
  fi
  if [ "$view" = quick ]; then
    printf '  Preferred DNS: %sStrict authenticated DoT verified%s\n' "$RG_GREEN" "$RG_RESET"
    printf '  Alternate groups: %s configured\n' "$count"
  else
    _Say_ 'DNS POLICY REVIEW'
    _Say_ '  Preferred DNS: VERIFIED'
    _Say_ "  Alternate pools: $count"
    _Say_ '  Health checks (host|type|rcode|count|data):'
    while IFS= read -r rule; do
      case "$rule" in ''|\#*) continue;; esac
      printf '    %s\n' "$rule"
    done < "$CHECKS"
  fi
  _Say_ ''
  if [ "$view" != web ]; then
    # Never hold a WAN lock, config lock, or priority reservation while an
    # administrator reads the policy or considers the approval prompt.
    # Monitoring therefore runs normally during an arbitrarily long review.
    _ReleasePolicyConfigLock_ || {
      _Fail_ 'Unable to release configuration lock before confirmation'
      return 1
    }
    _ReleasePolicyWANLock_ || {
      _Fail_ 'Unable to release DNS lock before confirmation'
      return 1
    }
    _ReleaseMaintenancePriority_ || {
      _Fail_ 'Unable to release interactive priority before confirmation'
      return 1
    }
    if [ "$view" = quick ]; then
      _ConfirmYesNo_ "$approval_prompt" quiet || return 1
    else
      _ConfirmYesNo_ "$approval_prompt" || return 1
    fi
  fi
  # Re-establish priority after consent, then verify the reviewed policy
  # under both locks before persisting any approval.
  if [ "$view" != web ]; then
    _AcquireWANLockForPolicy_ || return 1
    _AcquireConfigLockForPolicy_ || return 1
  fi
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
    [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ] || {
    _Fail_ 'WAN recovery state changed during review; approval refused'; return 1; }
  _SyncPreferredWANLocked_ || return 1
  _ValidateConfiguration_ >/dev/null || return 1
  [ "$(_ReadNVRAM_ dnspriv_enable)" = 1 ] &&
    [ "$(_ReadNVRAM_ dnspriv_profile)" = 1 ] &&
    _VerifyLiveEndpoints_ preferred || {
    _Fail_ 'Production Strict DoT changed during policy review; approval refused'; return 1; }
  [ ! -L "$POLICY_APPROVAL" ] && [ ! -L "$STATE_DIR" ] || {
    _Fail_ 'Unsafe approval storage path'; return 1; }
  mkdir -p "$STATE_DIR" || return 1
  staged="$STATE_DIR/.policy-approval-$$"
  [ ! -e "$staged" ] && [ ! -L "$staged" ] || return 1
  (umask 077; printf 'v5|%s\n' "$fingerprint" > "$staged") || return 1
  if [ "$(_GetPolicyFingerprint_)" != "$fingerprint" ] ||
     [ "$(_GetActiveWANPool_ 2>/dev/null)" != preferred ] ||
     ! _VerifyLiveEndpoints_ preferred ||
     [ -e "$PENDING_TRANSACTION" ] || [ -e "$RECOVERY_HOLD" ]; then
    rm -f "$staged"
    _Fail_ 'Policy, production Strict DoT, or WAN state changed during review; approval refused'
    return 1
  fi
  mv -f "$staged" "$POLICY_APPROVAL" || { rm -f "$staged"; return 1; }
  if [ "$view" = quick ]; then
    printf '  %sPolicy approved.%s\n' "$RG_GREEN" "$RG_RESET"
  else
    _Say_ 'DNS policy: APPROVED'
  fi
)

# A deliberate revocation disables BOTH policy consent and unattended switching.
# Disable switching first, under the same WAN lock used by scheduled operations.
# Reapproving alone must never reactivate an old automatic-failover marker.
_RevokePolicy_() (
  _ConfirmYesNo_ 'Revoke DNS policy approval (also disables automatic failover)?' || return 1
  RG_POLICY_WAN_HELD=0
  RG_POLICY_CONFIG_HELD=0
  RG_MAINTENANCE_PRIORITY_HELD=0
  # Confirmation happens before admission; the scheduler keeps working
  # while the operator reads the prompt.
  trap '_CleanupPolicyLocks_' EXIT
  trap 'exit 130' INT
  trap 'exit 143' HUP TERM
  _AcquireWANLockForPolicy_ || return 1
  [ ! -L "$AUTO_FAILOVER_MARKER" ] && [ ! -L "$POLICY_APPROVAL" ] || {
    _Fail_ 'Unsafe policy/authorization path; refusing revocation'; return 1; }
  rm -f "$AUTO_FAILOVER_MARKER" || {
    _Fail_ 'Unable to disable automatic WAN switching; approval not removed'; return 1; }
  rm -f "$POLICY_APPROVAL" || {
    _Fail_ 'Automatic switching disabled, but approval removal failed; review files'; return 1; }
  _Say_ 'DNS policy: REVOKED'
  _Say_ 'Automatic failover: OFF (monitoring unchanged)'
  if [ "$(_GetActiveWANPool_ 2>/dev/null || :)" != preferred ]; then
    _Say_ 'WARNING: WAN uses an alternate pool; automatic failback is OFF.'
  fi
)

_ManagePolicy_() {
  case "${1:-status}" in
    status) _SyncPreferredWAN_ && _ShowPolicyStatus_ ;;
    approve) _ApprovePolicy_ ;;
    revoke) _RevokePolicy_ ;;
    *) _Fail_ 'Usage: policy [status|approve|revoke]'; return 2 ;;
  esac
}

# A WAN-switch subprocess must release only a configuration lock that it
# acquired itself. The EXIT trap executes after function-local variables may
# have gone out of scope on BusyBox ash, so this ownership marker is NOT local.
# The switching function runs in a subshell, keeping the marker private to it.
_CleanupSwitchConfigLock_() {
  if [ "${RG_SWITCH_CONFIG_LOCK_OWNED:-0}" = 1 ]; then
    _ReleaseConfigLock_ >/dev/null 2>&1 || :
  fi
}

_SwitchDNSPool_() (
  local old new reason prev desired actual verified
  _RequireGatewayRole_ || return 1
  # Config commits may run during read-only probes, but not during WAN writes.
  # A maintenance caller can already own CONFIG_LOCK while holding WAN_LOCK.
  RG_SWITCH_CONFIG_LOCK_OWNED=0
  if [ "${RG_CONFIG_LOCK_ALREADY_HELD:-0}" = 1 ]; then
    if [ ! -d "$CONFIG_LOCK" ] || [ -L "$CONFIG_LOCK" ] ||
       [ ! -f "$CONFIG_LOCK/owner" ] || [ -L "$CONFIG_LOCK/owner" ] ||
       [ "$(cat "$CONFIG_LOCK/owner")" != "$$" ]; then
      _Fail_ 'Maintenance configuration lock ownership cannot be verified'
      return 1
    fi
  else
    if ! _AcquireConfigLock_; then
      _Fail_ 'Configuration commit in progress; WAN switch deferred'
      return 1
    fi
    RG_SWITCH_CONFIG_LOCK_OWNED=1
  fi

  trap '_CleanupSwitchConfigLock_' EXIT HUP INT TERM
  # Probes may run concurrently with a menu edit. A switch is allowed only
  # when the recorded policy epoch still matches the current configuration.
  # A maintenance request made during probing must stop any new scheduled
  # switch decision. A transaction already in progress still completes safely.
  if [ -n "${RG_MONITOR_POLICY_EPOCH:-}" ] && _MaintenancePriorityPending_; then
    _Say_ 'WAN SWITCH SAFETY HOLD: interactive maintenance has priority.'
    return 1
  fi

  if [ -n "${RG_MONITOR_POLICY_EPOCH:-}" ]; then
    if [ "$(_GetMonitorPolicyEpoch_)" != "$RG_MONITOR_POLICY_EPOCH" ]; then
      _Say_ 'WAN SWITCH SAFETY HOLD: configuration changed during DNS probing.'
      return 1
    fi
  fi
  old="$1"; new="$2"; reason="$3"
  case "$new" in
    filtered1|filtered2)
      [ "$new" != "$old" ] && [ "$#" -eq 4 ] &&
        _IsPreferredSubsetRulelist_ "$4" || {
        _Fail_ 'Refusing unverified or same-name filtered WAN target'; return 1; } ;;
    *) [ "$#" -eq 3 ] || return 1 ;;
  esac
  [ ! -e "$PREFERRED_SYNC" ] && [ ! -L "$PREFERRED_SYNC" ] || {
    _Fail_ 'Preferred synchronization is incomplete; no WAN switching'; return 1; }
  _CheckLiveSwitchSafety_ || return 1
  case "$reason" in
    'DNS answer policy failed') _CheckAutomaticFailoverAuthorization_ || return 1 ;;
    'preferred WAN resolvers recovered') _CheckAutomaticRecoveryAuthorization_ || return 1 ;;
  esac
  actual="$(_GetActiveWANPool_)" || return 1
  [ "$old" = "$actual" ] || { _Fail_ 'WAN pool changed during health check; refusing to switch'; return 1; }
  prev="$(_ReadWANRulelist_)"
  case "$new" in
    filtered1|filtered2) desired="$4" ;;
    *) desired="$(_BuildBackupRulelist_ "$new")" || return 1 ;;
  esac
  [ -n "$desired" ] || return 1
  [ "$prev" != "$desired" ] || return 0
  # Persist tracked pool state before updating WAN NVRAM.
  if [ "$new" != preferred ]; then
    (umask 077; printf '%s\n' "$new" > "$ACTIVE_POOL.new.$$"; \
      printf '%s\n' "$desired" > "$ACTIVE_RULELIST.new.$$") || {
        rm -f "$ACTIVE_POOL.new.$$" "$ACTIVE_RULELIST.new.$$"; return 1;
      }
  fi
  # Recheck immediately before journaling a new WAN write. Never create a
  # pending transaction if this device has become an AiMesh node meanwhile.
  _RequireGatewayRole_ || return 1
  # Journal the old and new rulelists before WAN changes.
  if ! _WriteSwitchIntent_ "$old" "$new" "$prev" "$desired"; then
    rm -f "$ACTIVE_POOL.new.$$" "$ACTIVE_RULELIST.new.$$"
    return 1
  fi
  if ! nvram set "dnspriv_rulelist=$desired"; then
    rm -f "$ACTIVE_POOL.new.$$" "$ACTIVE_RULELIST.new.$$"
    [ "$(_ReadWANRulelist_)" = "$prev" ] && _ClearSwitchIntent_ || :
    return 1
  fi
  if ! service restart_stubby; then
    _RollbackDNSSwitch_ "$prev" "$old" || :
    rm -f "$ACTIVE_POOL.new.$$" "$ACTIVE_RULELIST.new.$$"
    _LogEvent_ err "DNS SWITCH FAILED: production Stubby restart failed ($old -> $new); rollback attempted"
    _Fail_ 'Stubby restart failed; attempted to restore previous WAN pool'; return 1
  fi
  verified=1
  if ! _WaitForProductionPool_ "$new"; then verified=0; fi
  if [ "$verified" != 1 ]; then
    _RollbackDNSSwitch_ "$prev" "$old" || :
    rm -f "$ACTIVE_POOL.new.$$" "$ACTIVE_RULELIST.new.$$"
    _LogEvent_ err "DNS SWITCH FAILED: production Stubby validation failed ($old -> $new); rollback attempted"
    _Fail_ 'Production Stubby validation failed; rollback attempted'; return 1
  fi
  if [ "$new" = preferred ]; then
    rm -f "$ACTIVE_POOL" "$ACTIVE_RULELIST"
  else
    if ! mv "$ACTIVE_RULELIST.new.$$" "$ACTIVE_RULELIST" ||
       ! mv "$ACTIVE_POOL.new.$$" "$ACTIVE_POOL"; then
      _RollbackDNSSwitch_ "$prev" "$old" || :
      rm -f "$ACTIVE_POOL.new.$$" "$ACTIVE_RULELIST.new.$$"
      _LogEvent_ err 'DNS SWITCH FAILED: failover ownership could not be saved; rollback attempted'
      _Fail_ 'Unable to persist failover ownership; WAN rollback attempted'
      return 1
    fi
  fi
  _ClearSwitchIntent_ || {
    _LogEvent_ err 'DNS RECOVERY ATTENTION: WAN switched but transaction cleanup failed'
    _Fail_ 'WAN switched but transaction cleanup failed; manual recovery inspection required'; return 1; }
  rm -f "$MEMBER_HISTORY" || :
  if [ "$new" = preferred ]; then
    _LogEvent_ notice "DNS FAILBACK: $old -> preferred; Strict DoT verified ($reason)"
  elif [ "$old" = preferred ]; then
    _LogEvent_ warning "DNS FAILOVER: preferred -> $new; Strict DoT verified ($reason)"
  else
    _LogEvent_ warning "DNS POOL CHANGE: $old -> $new; Strict DoT verified ($reason)"
  fi
  _LogFilteredDNSMembership_ "$old" "$new" "$prev" "$desired" || :
  return 0
)

_ReadMonitoringState_() {
  local f
  f="$RUNTIME/state-counters"
  failures=0; recoveries=0
  if [ -f "$f" ]; then
    failures="$(sed -n 's/^failures=//p' "$f" | head -1)"
    recoveries="$(sed -n 's/^recoveries=//p' "$f" | head -1)"
    _IsValidAnswerCount_ "$failures" || failures=0
    _IsValidAnswerCount_ "$recoveries" || recoveries=0
  fi
}
_WriteMonitoringState_() {
  { _Say_ "failures=$failures"; _Say_ "recoveries=$recoveries"; } > "$RUNTIME/state-counters.new.$$"
  mv "$RUNTIME/state-counters.new.$$" "$RUNTIME/state-counters"
}

# A health-check cycle owns these temporary files and both locks only
# while explicitly acquired. Keep cleanup limited to its own probe processes.
_CleanupMonitorCycle_() {
  rm -f "$RUNTIME/health-response-$$.txt"

  rm -f "$RUNTIME/member-first-$$" \
        "$RUNTIME/member-confirm-$$" \
        "$RUNTIME/member-survivors-$$" \
        "$RUNTIME/monitor-checks-$$"

  if [ "${RG_CONFIG_HELD:-0}" = 1 ]; then
    _ReleaseConfigLock_ >/dev/null 2>&1 || :
  fi

  _ReleaseWANLock_ >/dev/null 2>&1 || :
}

_RunDNSHealthCheck_() (
  local current backup selected pool result alt_rc mode
  local status1 status2 survivors proposed target eligible confirm_needed switch_failure
  mode="${1:-manual}"
  RG_HEALTH_RUN_MODE="$mode"
  switch_failure=0

  # Never emit terminal escape codes into scheduled logs or captured output.
  # A direct manual CLI check and the menu's CH action share this path.
  RG_HEALTH_COLOR_ENABLED=0
  RG_HEALTH_SHOW_RESOLVERS=0
  RG_HEALTH_FAILED_RECORDS=0
  RG_HEALTH_FAILED_IDS=''
  RG_HEALTH_FAILURE_PHASES=''
  RG_HEALTH_PROBE_PHASE=active

  if [ "$mode" != scheduled ] && [ -t 1 ]; then
    RG_HEALTH_SHOW_RESOLVERS=1
    _SetMenuPalette_

    if [ -n "$RG_GREEN" ] && [ -n "$RG_RED" ]; then
      RG_HEALTH_COLOR_ENABLED=1
    fi
  fi
  [ -r "$PREF_RULELIST" ] || { _Fail_ 'Run enroll before monitoring or switching WAN DoT'; return 1; }
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -e "$RECOVERY_HOLD" ] || {
    _Fail_ 'Unresolved WAN transaction; use Maintenance & Recovery to inspect preferred-DNS restoration'; return 1; }
  if [ "$mode" = scheduled ] && _MaintenancePriorityPending_; then
    _Say_ 'SKIP: interactive maintenance has priority over scheduled DNS checks.'
    return 0
  fi
  if ! _AcquireWANLock_; then _Fail_ 'Another WAN watchdog or drill holds the lock'; return 1; fi
  status1="$RUNTIME/member-first-$$"; status2="$RUNTIME/member-confirm-$$"
  survivors="$RUNTIME/member-survivors-$$"
  # EXIT traps can run after local variables leave scope on router BusyBox ash.
  # Reconstruct exact per-process temp paths instead of referring to locals.
  trap '_CleanupMonitorCycle_' EXIT HUP INT TERM
  # Close the admission race if maintenance requested priority while the
  # scheduler was waiting for its WAN lock.
  if [ "$mode" = scheduled ] && _MaintenancePriorityPending_; then
    _Say_ 'SKIP: maintenance requested while scheduler was acquiring the WAN lock.'
    return 0
  fi
  RG_CONFIG_HELD=0
  if ! _AcquireConfigLock_; then
    if [ "$mode" = scheduled ]; then
      _Say_ 'SKIP: configuration commit in progress; next scheduled cycle will retry.'
      return 0
    fi
    _Fail_ 'Configuration commit in progress; retry the manual health check'
    return 1
  fi
  RG_CONFIG_HELD=1
  _SyncPreferredWANLocked_ || return 1
  _ValidateConfiguration_ >/dev/null || return 1
  _PrepareResolverPools_ || return 1
  # Record the preferred endpoint identities *with this scheduled cycle*.
  # wanN is only a roster position: after an ASUS WAN edit it may refer to a
  # different TLS endpoint. Never reconstruct old identities using a newer
  # preferred-providers file at WebUI publication time.
  if [ "$mode" = scheduled ] && [ -f "$PREF_PROVIDERS" ] &&
     [ ! -L "$PREF_PROVIDERS" ]; then
    LC_ALL=C awk -F'|' '
      $1 ~ /^wan[0-9]+$/ && $2 ~ /^[0-9a-fA-F:.]+$/ &&
      $3 ~ /^[A-Za-z0-9_.-]+$/ && $5 ~ /^[0-9]+$/ &&
      ($5+0)>0 && ($5+0)<=65535 {
        print "WEBUI RESOLVER IDENTITY|"$1"|"$2"|"$3"|"$5
      }
    ' "$PREF_PROVIDERS"
  fi
  # Capture both the checks and the policy fingerprint under CONFIG_LOCK.
  # Once this snapshot is prepared, lengthy DNS probes need no config lock.
  RG_MONITOR_CHECKS="$RUNTIME/monitor-checks-$$"
  if [ -e "$RG_MONITOR_CHECKS" ] || [ -L "$RG_MONITOR_CHECKS" ]; then
    return 1
  fi

  if ! cp "$CHECKS" "$RG_MONITOR_CHECKS"; then
    return 1
  fi
  RG_MONITOR_POLICY_EPOCH="$(_GetMonitorPolicyEpoch_)" || return 1

  if ! _ReleaseConfigLock_; then
    _Fail_ 'Unable to release config lock'
    return 1
  fi
  RG_CONFIG_HELD=0
  current="$(_GetActiveWANPool_)" || { _Fail_ 'Active WAN NVRAM list differs from enrolled state; refusing'; return 1; }
  _RequireProbeDependencies_ || return 1
  _ReadMonitoringState_
  _Say_ "ROUTER WAN DoT pool=$current preferred=preferred failures=$failures recoveries=$recoveries"
  RG_HEALTH_PROBE_PHASE=active
  case "$current" in
    preferred|filtered1|filtered2)
      if _ProbeWANMemberStatuses_ "$current" "$status1"; then result=0
      else result=$?; fi ;;
    *)
      if _ProbeResolverPool_ "$current"; then result=0
      else result=$?; fi ;;
  esac
  if [ "$result" -eq 0 ]; then
    if [ "$mode" = scheduled ]; then
      _LogHealthRecovered_ "DNS RECOVERED: WAN pool $current health checks are passing" || :
      if [ "$current" = preferred ]; then _LogHealthyHeartbeat_ || :; fi
    fi
    if [ "$current" = preferred ] || [ "$current" = filtered1 ] || [ "$current" = filtered2 ]; then
      _UpdateWANHistory_ "$current" "$status1" || {
        _Fail_ 'Unable to preserve per-resolver health observations'; return 1;
      }
    fi
    failures=0
    if [ "$current" != preferred ]; then
      RG_HEALTH_PROBE_PHASE=preferred
      if [ "${RG_HEALTH_SHOW_RESOLVERS:-0}" = 1 ]; then
        printf '\n  %sChecking preferred pool for possible recovery (not the active pool):%s\n' \
          "$RG_CYAN" "$RG_RESET"
      fi
      if _ProbeResolverPool_ preferred; then
        recoveries=$((recoveries+1))
        if [ "$recoveries" -ge "$RECOVERY_THRESHOLD" ]; then
          if [ "$mode" = scheduled ] && _CheckAutomaticRecoveryAuthorization_; then
            if _SwitchDNSPool_ "$current" preferred 'preferred WAN resolvers recovered'; then
              recoveries=0
            else
              switch_failure=3
            fi
          else
            _Say_ 'MONITOR ONLY: preferred resolvers recovered; automatic WAN failback not authorized.'
          fi
        fi
      else recoveries=0; fi
    else recoveries=0; fi
  elif [ "$result" -eq 2 ]; then
    failures=0; recoveries=0
    _Say_ 'POLICY INCONCLUSIVE: probe returned an unclassifiable result; no WAN switch.'
    [ "$mode" != scheduled ] || _LogEventOnce_ "inconclusive-$current" "DNS POLICY INCONCLUSIVE: pool=$current; automatic switching blocked" || :
  else
    recoveries=0; failures=$((failures+1))
    [ "$mode" != scheduled ] || _LogEventOnce_ "degraded-$current" "DNS DEGRADED: pool=$current; failure confirmation in progress" || :
    confirm_needed=0
    if [ "$mode" = scheduled ] && [ "$FAST_CONFIRM_SECONDS" -gt 0 ] &&
       [ "$failures" -lt "$FAIL_THRESHOLD" ]; then
      _Say_ "FAST CONFIRM: resolver failure; rechecking in ${FAST_CONFIRM_SECONDS}s (no WAN writes during delay)."
      sleep "$FAST_CONFIRM_SECONDS"
      confirm_needed=1
    elif [ "$failures" -ge "$FAIL_THRESHOLD" ]; then
      # Even if fast confirmation is disabled, require two independent member
      # observations before excluding anything from a live WAN rulelist.
      confirm_needed=1
    fi
    if [ "$confirm_needed" -eq 1 ]; then
      if ! _CheckBootReadiness_ ||
         [ "$(_GetActiveWANPool_ 2>/dev/null || :)" != "$current" ] ||
         [ -e "$PENDING_TRANSACTION" ] || [ -e "$RECOVERY_HOLD" ]; then
        failures=0
        _Say_ 'FAST CONFIRM SKIP: readiness/pool/recovery state changed; no WAN switch.'
        _WriteMonitoringState_
        return 0
      fi
      case "$current" in
        preferred|filtered1|filtered2)
          if _ProbeWANMemberStatuses_ "$current" "$status2"; then alt_rc=0
          else alt_rc=$?; fi ;;
        *)
          if _ProbeResolverPool_ "$current"; then alt_rc=0
          else alt_rc=$?; fi ;;
      esac
      case "$current" in
        preferred|filtered1|filtered2)
          _UpdateWANHistory_ "$current" "$status1" "$status2" || {
            _Fail_ 'Unable to preserve per-resolver health observations'; return 1;
          } ;;
      esac
      if [ "$alt_rc" -eq 0 ]; then
        _Say_ 'INTERMITTENT DNS: first observation failed, confirmation passed; failure evidence retained.'
        # The 6-observation history, not a single successful confirmation,
        # decides whether flapping members have enough independent evidence.
      elif [ "$alt_rc" -eq 2 ]; then
        _Say_ 'FAST CONFIRM INCONCLUSIVE: malformed/unknown result; no WAN switch.'
        _WriteMonitoringState_
        return 0
      fi
      if [ "$alt_rc" -ne 0 ] && [ "$mode" = scheduled ] &&
         [ "$FAST_CONFIRM_SECONDS" -gt 0 ] && [ "$failures" -lt "$FAIL_THRESHOLD" ]; then
        failures=$((failures+1))
        _Say_ "FAST CONFIRM FAILED: two resolver-failure evaluations; failures=$failures threshold=$FAIL_THRESHOLD."
      fi
    fi
    if [ "$failures" -ge "$FAIL_THRESHOLD" ] ||
       { [ -n "$status2" ] && [ -s "$status2" ] &&
         _HasIntermittentFailureEvidence_ "$MEMBER_HISTORY"; }; then
      if [ "$mode" = scheduled ]; then
        if ! _CheckBootReadiness_ ||
           [ "$(_GetActiveWANPool_ 2>/dev/null || :)" != "$current" ] ||
           [ -e "$PENDING_TRANSACTION" ] || [ -e "$RECOVERY_HOLD" ]; then
          failures=0
          _Say_ 'FAILOVER SAFETY HOLD: readiness/pool/recovery changed; no WAN switch.'
          _WriteMonitoringState_; return 0
        fi
      fi
      selected=''; proposed=''; eligible=1
      case "$current" in
        preferred|filtered1|filtered2)
          # Permit individually confirmed failures even if unrelated members
          # fluctuate. Keep any fluctuating member in its existing state, but
          # require at least one independent PASS/PASS member before pruning.
          # Only classified endpoint failures are eligible. Malformed member
          # inventory, unclassifiable probe results or no PASS/PASS survivor
          # prevent WAN pruning. All confirmed failures may prompt evaluation
          # of an independently verified alternative pool.
          if [ ! -s "$status2" ]; then
            eligible=0
            _Say_ '  FAILOVER SAFETY HOLD: no second member observation.'
          elif _PlanConfirmedWANExclusion_ "$status1" "$status2" "$survivors" "$MEMBER_HISTORY"; then
            proposed="$(_BuildFilteredRulelistFromMembers_ "$survivors")" || proposed=''
            if [ -n "$proposed" ] && [ "$proposed" != "$(_ReadWANRulelist_)" ]; then
              case "$current" in filtered1) target=filtered2;; *) target=filtered1;; esac
              selected="$target"
              _Say_ '  Confirmed unhealthy endpoint(s), including corroborated intermittent failures; unconfirmed changing members retained.'
            else
              eligible=0
              _Say_ '  FAILOVER SAFETY HOLD: no verified changed WAN subset; retaining current WAN DNS.'
            fi
          else
            case "$?" in
              3) _Say_ '  All active WAN endpoints confirmed unhealthy; evaluating verified alternate DNS pools.' ;;
              1) eligible=0
                 _Say_ '  No individually confirmed failing WAN endpoint; retaining current WAN DNS.' ;;
              4) eligible=0
                 _Say_ '  FAILOVER SAFETY HOLD: no independently confirmed healthy WAN survivor.' ;;
              *) eligible=0
                 _Say_ '  FAILOVER SAFETY HOLD: inconsistent member inventory or inconclusive policy.' ;;
            esac
          fi ;;
      esac
      if [ -n "$selected" ]; then
        if [ "$mode" = scheduled ] && _CheckAutomaticFailoverAuthorization_; then
          if _SwitchDNSPool_ "$current" "$selected" 'DNS answer policy failed' "$proposed"; then
            failures=0
            _Say_ '  Confirmed failing WAN endpoint(s) excluded; remaining configured upstreams retained (changing statuses not presumed healthy).'
          else
            switch_failure=3
          fi
        else
          _Say_ '  MONITOR ONLY: proposed endpoint exclusion not applied; no WAN change.'
        fi
      elif [ "$eligible" -ne 1 ]; then
        _Say_ '  FAILOVER SAFETY HOLD: confirmed-safe subset unavailable; retaining current WAN DNS.'
      else
        # All preferred endpoints failed consistently, or current independent
        # backup pool failed. Verify an eligible alternate before writing WAN.
        while IFS='|' read -r pool backup _; do
          case "$current:$pool" in
            preferred:backup[0-9]*|preferred:wanpool[0-9]*|filtered1:backup[0-9]*|filtered1:wanpool[0-9]*|filtered2:backup[0-9]*|filtered2:wanpool[0-9]*|backup[0-9]*:backup[0-9]*|backup[0-9]*:wanpool[0-9]*|wanpool[0-9]*:backup[0-9]*|wanpool[0-9]*:wanpool[0-9]*) :;;
            *) continue;;
          esac
          [ "$pool" != "$current" ] || continue
          _Say_ "  Checking alternate DNS pool $pool ($backup)"
          RG_HEALTH_PROBE_PHASE=alternate
          if _ProbeResolverPool_ "$pool" && _ProbeResolverPool_ "$pool"; then
            selected="$pool"; break
          fi
        done < "$POOLS"
        if [ -n "$selected" ]; then
          if [ "$mode" = scheduled ] && _CheckAutomaticFailoverAuthorization_; then
            if _SwitchDNSPool_ "$current" "$selected" 'DNS answer policy failed'; then
              failures=0
            else
              switch_failure=3
            fi
          else
            _Say_ '  MONITOR ONLY: alternate DNS pool healthy; no WAN switch authorized.'
          fi
        else
          _Say_ 'NO VERIFIED ELIGIBLE SUBSET OR INDEPENDENT BACKUP; keeping current WAN DNS (no downgrade).'
          [ "$mode" != scheduled ] || _LogEventOnce_ "no-backup-$current" "DNS ALERT: no confirmed safe WAN subset or independent backup; retaining current Strict DoT" || :
        fi
      fi
    fi
  fi
  # Discard observations and counters derived from an obsolete policy.
  # Any actual WAN write has an additional epoch guard at the switch boundary.
  if [ "$(_GetMonitorPolicyEpoch_)" != "$RG_MONITOR_POLICY_EPOCH" ]; then
    failures=0
    recoveries=0
    rm -f "$MEMBER_HISTORY" || :
    _Say_ 'MONITOR SAFETY HOLD: configuration changed during health check; counters reset.'
    switch_failure=0
  fi
  # Surface an attempted-but-failed DNS switch to cron/CLI even when
  # rollback was successful. 0 means no switch failed (including monitor-only
  # and no-authorized-candidate outcomes); 3 identifies a switch failure.
  if [ "$mode" = scheduled ]; then
    if ! _WriteMonitoringState_; then
      _Fail_ 'Unable to persist DNS health counters'
      [ "$switch_failure" -ne 0 ] || return 1
    fi
  fi
  _PrintManualHealthSummary_
  return "$switch_failure"
)

# Only interactive setup / an explicit dependencies command may install packages.
# Never run opkg from cron, boot reconciliation, health checks or failover.
# Entware itself is an operator-managed prerequisite; do not bootstrap it.
_EnsureDigDependency_() {
  # Quick Setup verifies the dependency again, but an already-installed dig
  # needs no second success message. Explicit dependency checks stay verbose.
  if [ -x "$DIG" ]; then
    if [ "${1:-}" != quiet ]; then
      _Say_ "DNS dependency ready: $DIG is available (nothing to install)."
    fi
    return 0
  fi
  _Say_ "Entware DNS query tool is missing: $DIG"
  if [ ! -x "$ENTWARE_OPKG" ]; then
    _Fail_ 'Entware is not installed or opkg is unavailable. Install Entware using amtm, then restart Quick Setup.'
    return 1
  fi
  _Say_ 'ResolvGuard needs the Entware bind-dig package for DNS response checks.'
  _ConfirmYesNo_ 'Install bind-dig with Entware now?' || {
    _Fail_ 'bind-dig is required; installation cancelled. No DNS settings were changed.'
    return 1
  }
  _Say_ 'Refreshing Entware package lists...'
  if ! "$ENTWARE_OPKG" update; then
    _Fail_ 'Entware package index update failed; bind-dig was not installed by ResolvGuard.'
    return 1
  fi
  _Say_ 'Installing bind-dig...'
  if ! "$ENTWARE_OPKG" install bind-dig; then
    _Fail_ 'Entware could not install bind-dig. Review opkg output before retrying.'
    return 1
  fi
  if [ ! -x "$DIG" ]; then
    _Fail_ "bind-dig installation finished but $DIG is still unavailable. Check Entware installation."
    return 1
  fi
  _Say_ 'Dependency ready: bind-dig provides /opt/bin/dig.'
  return 0
}

# Installer-only progress presentation: colors on an interactive terminal,
# with a brief pause between successful phases so SSH users can read them.
# Never delay unattended/redirected output or the normal runtime/cron paths.
_ShowInstallStage_() {
  printf '\n  %s%s[%s/4] %s%s\n' "$RG_CYAN" "$RG_BOLD" "$1" "$2" "$RG_RESET"
  printf '  %s\n' '------------------------------------------------------------'
}

_InstallProgressPause_() {
  if [ -t 0 ] && [ -t 1 ]; then
    sleep "${1:-1}"
  fi
}

# AMTM-style installation lifecycle. The installer performs no DNS enrollment,
# cron writes, WAN changes, or automatic-failover approval. It installs the
# independent services-start hook required to restore the WebUI after reboot. Quick Setup remains
# the separate, operator-driven next step.
_IsInstallationComplete_() {
  [ "$ROOT" = "$INSTALL_ROOT" ] &&
    [ -f "$INSTALL_ROOT/resolvguard.sh" ] && [ ! -L "$INSTALL_ROOT/resolvguard.sh" ] &&
    [ -f "$INSTALL_MARKER" ] && [ ! -L "$INSTALL_MARKER" ] &&
    grep -Fx "ResolvGuard installation complete (schema $CONFIG_SCHEMA)" "$INSTALL_MARKER" >/dev/null 2>&1
}

_InstallPrerequisites_() {
  local cmd
  [ -x "$STUBBY" ] || { _Fail_ "Merlin firmware Stubby is unavailable: $STUBBY"; return 1; }
  [ -r "$CA_FILE" ] || { _Fail_ "TLS CA certificate bundle is unavailable: $CA_FILE"; return 1; }
  for cmd in nvram cru service awk grep sed cp cmp chmod ln mkdir rm sh; do
    which "$cmd" >/dev/null 2>&1 || { _Fail_ "Required router command missing: $cmd"; return 1; }
  done
  [ -f "$SOURCE_FILE" ] && [ ! -L "$SOURCE_FILE" ] && sh -n "$SOURCE_FILE" || {
    _Fail_ 'Installation source script is missing, unsafe or syntactically invalid'; return 1;
  }
  _EnsureDigDependency_ || return 1
  return 0
}

# The WebUI is a GitHub raw-repository companion file installed beside resolvguard.sh. The HTML
# includes its own dashboard CSS/JS; only live JSON feeds remain under /ext.
_WebUIAssetURL_() {
  case "$1" in
    development) printf '%s/refs/heads/dev/ResolvGuard.asp' "$SCRIPT_URL_BASE" ;;
    stable) printf '%s/refs/heads/main/ResolvGuard.asp' "$SCRIPT_URL_BASE" ;;
    *) return 1 ;;
  esac
}
# No ASP build tag synchronization: update downloads the current ASP from the
# selected channel whenever a script update is applied. Preserve the extra
# arguments accepted by historical callers, but do not inspect their values.
_VerifyWebUIAsset_() {
  local candidate
  candidate="$1"
  [ -f "$candidate" ] && [ ! -L "$candidate" ] && [ -s "$candidate" ] || return 1
  [ "$(wc -c < "$candidate")" -le 262144 ] || return 1
  grep -Fx '<!-- ResolvGuard WebUI Integration v1 -->' "$candidate" >/dev/null 2>&1 &&
    grep -F '<template id="rg_inline_dashboard">' "$candidate" >/dev/null 2>&1 &&
    grep -F 'function rgRequestManualCheck()' "$candidate" >/dev/null 2>&1 &&
    grep -F 'id="runHealthCheck"' "$candidate" >/dev/null 2>&1 &&
    grep -F 'rgLoadEmbedded();' "$candidate" >/dev/null 2>&1 &&
    ! grep -F '/ext/ResolvGuard/dashboard.htm' "$candidate" >/dev/null 2>&1
}
_FetchWebUIAsset_() {
  local dest version tag channel url
  dest="$1";version="$2";tag="$3";channel="$4"
  [ ! -e "$dest" ] && [ ! -L "$dest" ] || return 1
  # Always fetch the independent companion ASP from the selected branch's
  # raw GitHub URL. A stale local checkout must never shadow that source.
  url="$(_WebUIAssetURL_ "$channel" "$version")" || return 1
  _FetchHTTPS_ "$url" "$dest" || return 1
  if ! _VerifyWebUIAsset_ "$dest" "$version" "$tag" "$channel"; then
    rm -f "$dest"
    _Fail_ 'Downloaded WebUI ASP failed identity, content or size verification'
    return 1
  fi
  # The ASP is an independent raw-branch companion. Feature support in its
  # UI must never block installation of an otherwise valid dashboard.
  chmod 644 "$dest" || return 1
}

# For an already complete installation, repair a missing single-file WebUI
# without touching DNS state or changing a preexisting unexpected file.
_EnsureInstalledWebUIAsset_() (
  target="$INSTALL_ROOT/ResolvGuard.asp"
  channel="$UPDATE_CHANNEL"
  if [ -f "$target" ] && [ ! -L "$target" ] &&
     _VerifyWebUIAsset_ "$target" "$SCRIPT_VERSION" "$SCRIPT_VERSTAG" "$channel"; then
    exit 0
  fi
  # Fresh-install and missing-file self-healing only. Do not migrate unshipped
  # development candidate assets or replace unexpected existing files.
  if [ -e "$target" ] || [ -L "$target" ]; then
    _Fail_ 'Existing WebUI ASP failed integrity validation; refusing to overwrite it'
    exit 1
  fi
  stage="$INSTALL_ROOT/.ResolvGuard.asp.install.$$"
  [ ! -e "$stage" ] && [ ! -L "$stage" ] || exit 1
  trap 'rm -f "$stage"' EXIT HUP INT TERM
  _FetchWebUIAsset_ "$stage" "$SCRIPT_VERSION" "$SCRIPT_VERSTAG" "$channel" || exit 1
  [ ! -e "$target" ] && [ ! -L "$target" ] || exit 1
  mv "$stage" "$target" || exit 1
  if ! _VerifyWebUIAsset_ "$target" "$SCRIPT_VERSION" "$SCRIPT_VERSTAG" "$channel"; then
    _Fail_ 'Newly installed WebUI ASP failed verification'
    rm -f "$target" || :
    exit 1
  fi
)
# Determine whether Merlin is actually serving our current installed ASP.
# Checking the persistent file alone is insufficient: /www and the WAN menu
# are volatile and can be absent after a legacy script-only update.
_IsInstalledWebUIMounted_() (
  target="$INSTALL_ROOT/ResolvGuard.asp"
  [ -f "$target" ] && [ ! -L "$target" ] || exit 1
  [ -f /www/require/modules/menuTree.js ] &&
    grep -Fq 'tabName: "ResolvGuard"' /www/require/modules/menuTree.js || exit 1
  _RGServiceHookCurrent_ >/dev/null 2>&1 || exit 1
  for title in /www/user/user*.title; do
    [ -f "$title" ] || continue
    [ "$(cat "$title" 2>/dev/null)" = ResolvGuard ] || continue
    page="${title%.title}.asp"
    [ -f "$page" ] && cmp -s "$target" "$page" && exit 0
  done
  exit 1
)

# Best-effort migration for installs previously updated by a script-only
# updater. The ASP is independently downloaded from the current raw branch,
# then the authenticated Merlin page is registered. Failure must never block
# the existing SSH menu, scheduled DNS checks or recovery mechanisms.
_BootstrapExistingWebUI_() (
  [ "$ROOT" = "$INSTALL_ROOT" ] && _IsInstallationComplete_ || exit 0
  bootstrap_lock="$RUNTIME/webui-bootstrap.lock"
  if [ -L "$bootstrap_lock" ] ||
     { [ -e "$bootstrap_lock" ] && [ ! -f "$bootstrap_lock" ]; }; then
    _Say_ 'NOTICE: unexpected WebUI bootstrap lock; skipped for safety'
    exit 1
  fi
  exec 7> "$bootstrap_lock" || exit 1
  # Another normal menu, boot hook, or installer can finish this in parallel.
  flock -n 7 || exit 0

  # UI and DNS monitoring share one startup callback but not an enrollment.
  # Always keep it installed, even for monitoring-disabled installations.
  if ! _InstallScheduleHook_ quiet; then
    _Say_ 'NOTICE: Could not register ResolvGuard services-start; reboot recovery unavailable'
    exit 1
  fi
  if ! _EnsureInstalledWebUIAsset_; then
    _Say_ 'NOTICE: WebUI asset bootstrap failed; DNS monitoring and CLI remain available'
    exit 1
  fi
  _IsInstalledWebUIMounted_ && exit 0
  if [ ! -d /www/user ] || [ ! -f /www/require/modules/menuTree.js ]; then
    _Say_ 'NOTICE: Merlin WebUI not ready; mounting deferred until next startup or menu'
    exit 1
  fi
  if ! _RGWebUI_ mount > /tmp/resolvguard-webui-bootstrap-mount.log 2>&1; then
    _Say_ 'NOTICE: WebUI mounting failed; see /tmp/resolvguard-webui-bootstrap-mount.log'
    exit 1
  fi
  _RGWebUI_ publish > /tmp/resolvguard-webui-bootstrap-publish.log 2>&1 ||
    _Say_ 'NOTICE: WebUI mounted, but the initial snapshot is not yet available'
  _Say_ 'ResolvGuard WebUI installed and mounted in Merlin WAN menu.'
)

# Repair an ASP that was omitted by an old script-only updater. This must run
# from the NEW installed script on a subsequent ordinary invocation, regardless
# of whether DNS monitoring is enabled. It deliberately does not run during
# uninstall, a channel switch to a DIFFERENT branch, or an amtm offline probe.
# In unattended contexts, never delay or alter a DNS check's result: spawn a
# best-effort repair with a dedicated /tmp log. The bootstrap's nonblocking
# flock serializes simultaneous manual, cron and startup attempts.
_MaybeRepairWebUIOnInvocation_() {
  local hook
  [ "$ROOT" = "$INSTALL_ROOT" ] && _IsInstallationComplete_ || return 0
  # Both the volatile Merlin mount AND the persistent services-start hook
  # must be present. A manually mounted page with no boot hook also needs
  # repair, or it will disappear on the next reboot.
  hook="$HOOK_DIR/services-start"
  if _VerifyWebUIAsset_ "$INSTALL_ROOT/ResolvGuard.asp" &&
     _IsInstalledWebUIMounted_ &&
     [ -f "$hook" ] && [ ! -L "$hook" ] &&
     grep -Fqx "$(_StartupHookLine_)" "$hook" &&
     _CheckOwnedStartupHook_ >/dev/null 2>&1; then
    return 0
  fi
  case "${1:-normal}" in
    background)
      ( _BootstrapExistingWebUI_ ) > /tmp/resolvguard-webui-selfheal.log 2>&1 &
      ;;
    *)
      if [ -t 0 ] && [ -t 1 ]; then
        _BootstrapExistingWebUI_ || :
      else
        ( _BootstrapExistingWebUI_ ) > /tmp/resolvguard-webui-selfheal.log 2>&1 &
      fi
      ;;
  esac
  return 0
}

_InstallResolvGuard_() (
  # The EXIT trap runs after shell function-local variables may have gone out
  # of scope on BusyBox ash. This function already runs in a subshell, so
  # keep cleanup state in that subshell rather than declaring it local.
  target="$INSTALL_ROOT/resolvguard.sh"
  source_lock="$INSTALL_ROOT/.install-in-progress"
  stage="$INSTALL_ROOT/.resolvguard.install.$$"
  marker_stage="$STATE_DIR/.installation-complete.$$"
  asp_target="$INSTALL_ROOT/ResolvGuard.asp"
  asp_stage="$INSTALL_ROOT/.ResolvGuard.asp.install.$$"
  asp_installed=0
  new_install=0
  created_marker=0
  owned_lock=0
  published_target=0
  if _IsInstallationComplete_; then
    _InstallPrerequisites_ || exit 1
    _InitializeMissingConfiguration_ || exit 1
    # Repair AND mount the WebUI after an older script-only channel update.
    # Mount failure is visual only; never block existing DNS functionality.
    _BootstrapExistingWebUI_ || :
    _Say_ 'ResolvGuard is already installed; existing configuration preserved.'
    _InstallLauncher_ || :
    exit 0
  fi
  if [ -L "$INSTALL_ROOT" ] || { [ -e "$INSTALL_ROOT" ] && [ ! -d "$INSTALL_ROOT" ]; }; then
    _Fail_ "Unsafe installation directory: $INSTALL_ROOT"; exit 1
  fi
  # A preexisting, unmatched target must never be overwritten by a staged
  # installer. Invoke that installed script's 'install' command to recover it.
  if [ -e "$target" ] || [ -L "$target" ]; then
    [ -f "$target" ] && [ ! -L "$target" ] && [ "$SOURCE_FILE" = "$target" ] || {
      _Fail_ 'Unrecognized incomplete installation at target; refusing to overwrite it'; exit 1;
    }
    # Only genuinely new, unconfigured installs are eligible for failed-install
    # script deletion. Do not strand a previous DNS-enrolled installation.
    if [ ! -e "$PREF_RULELIST" ] && [ ! -L "$PREF_RULELIST" ] &&
       [ ! -e "$SCHEDULE_MARKER" ] && [ ! -L "$SCHEDULE_MARKER" ] &&
       [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
       [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ] &&
       [ ! -e "$INSTALL_MARKER" ] && [ ! -L "$INSTALL_MARKER" ]; then
      new_install=1
    fi
  fi
  # Acquire the installer lock before dependency installation and cleanup.
  # This prevents a failed concurrent invocation from removing another
  # installer's in-flight main script.
  (umask 077; mkdir -p "$INSTALL_ROOT") || { _Fail_ 'Cannot create installation directory'; exit 1; }
  [ ! -L "$INSTALL_ROOT" ] || { _Fail_ 'Unsafe installation directory symlink'; exit 1; }
  (umask 077; mkdir "$source_lock") 2>/dev/null || {
    _Fail_ 'Another install is in progress (or an install lock needs attention)'; exit 1;
  }
  owned_lock=1
  _SetMenuPalette_
  printf '\n%s%s  ResolvGuard Installation — Initializing%s\n' "$RG_YELLOW" "$RG_BOLD" "$RG_RESET"
  _ShowInstallStage_ 1 'Checking router prerequisites and DNS dependency'
  _InstallationCleanup_() {
    cleanup_rc=$?
    rm -f "$stage" "$marker_stage" "$asp_stage" 2>/dev/null || :
    if [ "$cleanup_rc" -ne 0 ] && [ "$asp_installed" = 1 ]; then
      rm -f "$asp_target" || :
    fi
    if [ "$cleanup_rc" -ne 0 ] && [ "$created_marker" = 1 ]; then
      rm -f "$INSTALL_MARKER" || :
    fi
    if [ "$cleanup_rc" -ne 0 ] && { [ "$new_install" = 1 ] || [ "$published_target" = 1 ]; }; then
      rm -f "$target" || :
    fi
    if [ "$owned_lock" = 1 ]; then
      rmdir "$source_lock" 2>/dev/null || :
    fi
  }
  trap '_InstallationCleanup_' EXIT
  trap 'exit 130' INT
  trap 'exit 143' HUP TERM
  _InstallPrerequisites_ || exit 1
  printf '  %sRouter prerequisites verified.%s\n' "$RG_GREEN" "$RG_RESET"
  _InstallProgressPause_
  _ShowInstallStage_ 2 'Preparing configuration files'
  _InitializeMissingConfiguration_ || exit 1
  printf '  %sConfiguration files ready.%s\n' "$RG_GREEN" "$RG_RESET"
  _InstallProgressPause_
  _ShowInstallStage_ 3 'Publishing the installed script and state'
  [ -d "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ] || {
    [ ! -e "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ] || {
      _Fail_ 'Unsafe state directory'; exit 1;
    }
    (umask 077; mkdir "$STATE_DIR") || { _Fail_ 'Cannot create install state'; exit 1; }
  }
  # A power loss between writing the marker and atomically publishing the
  # main script can leave a marker with no installed file. Safely recover
  # ONLY our exact known marker in this case (never any DNS/recovery state).
  if [ -f "$INSTALL_MARKER" ] && [ ! -L "$INSTALL_MARKER" ] &&
     [ ! -e "$target" ] && [ ! -L "$target" ] &&
     grep -Fx "ResolvGuard installation complete (schema $CONFIG_SCHEMA)" "$INSTALL_MARKER" >/dev/null 2>&1; then
    rm -f "$INSTALL_MARKER" || { _Fail_ 'Cannot clear interrupted installation marker'; exit 1; }
  fi
  [ ! -e "$INSTALL_MARKER" ] && [ ! -L "$INSTALL_MARKER" ] || {
    _Fail_ 'Incomplete or unsafe installation marker already exists'; exit 1;
  }
  [ ! -e "$marker_stage" ] && [ ! -L "$marker_stage" ] || exit 1
  (umask 077; printf 'ResolvGuard installation complete (schema %s)\n' "$CONFIG_SCHEMA" > "$marker_stage") || exit 1
  # Stage script first. The final main-file path is created atomically only
  # after prerequisites and configuration are ready.
  if [ "$SOURCE_FILE" != "$target" ]; then
    [ ! -e "$stage" ] && [ ! -L "$stage" ] || exit 1
    cp "$SOURCE_FILE" "$stage" && chmod 755 "$stage" &&
      cmp -s "$SOURCE_FILE" "$stage" && sh -n "$stage" || {
      _Fail_ 'Failed to verify staged main script'; exit 1;
    }
    [ ! -e "$target" ] && [ ! -L "$target" ] || {
      _Fail_ 'Main script target appeared during installation; refusing to overwrite'; exit 1;
    }
  fi
  # No completed installation marker until the single WebUI page is safely
  # present. Never overwrite a preexisting unknown asset during fresh install.
  if [ -e "$asp_target" ] || [ -L "$asp_target" ]; then
    [ -f "$asp_target" ] && [ ! -L "$asp_target" ] &&
      _VerifyWebUIAsset_ "$asp_target" "$SCRIPT_VERSION" "$SCRIPT_VERSTAG" "$UPDATE_CHANNEL" || {
      _Fail_ 'Incomplete install contains unexpected WebUI ASP; inspect it before retrying';exit 1;
    }
  else
    _FetchWebUIAsset_ "$asp_stage" "$SCRIPT_VERSION" "$SCRIPT_VERSTAG" "$UPDATE_CHANNEL" || exit 1
    [ ! -e "$asp_target" ] && [ ! -L "$asp_target" ] || exit 1
    mv "$asp_stage" "$asp_target" || { _Fail_ 'Could not publish WebUI ASP';exit 1; }
    asp_installed=1
  fi
  mv "$marker_stage" "$INSTALL_MARKER" || { _Fail_ 'Cannot record installation readiness'; exit 1; }
  created_marker=1
  if [ "$SOURCE_FILE" != "$target" ]; then
    ln "$stage" "$target" 2>/dev/null || {
      _Fail_ 'Cannot atomically publish main script'; exit 1;
    }
    published_target=1
  fi
  _IsInstallationComplete_ || { _Fail_ 'Installation verification failed'; exit 1; }
  printf '  %sResolvGuard installed successfully:%s %s\n' "$RG_GREEN" "$RG_RESET" "$target"
  if ! _InstallScheduleHook_ quiet; then
    _Say_ '  NOTICE: Persistent WebUI startup registration failed; check JFFS custom scripts.'
  fi
  # Native WebUI mounting is best-effort: its ASP has already been fetched and
  # verified, while firmware's /www tree may not be ready until startup.
  if _RGWebUI_ mount >/tmp/resolvguard-webui-install-mount.log 2>&1; then
    _RGWebUI_ publish >/dev/null 2>&1 || :
    _Say_ '  ResolvGuard WebUI mounted under WAN.'
  else
    _Say_ '  NOTICE: WebUI asset installed; page mount will retry at router startup.'
  fi
  _InstallProgressPause_
  _ShowInstallStage_ 4 'Preparing the optional command launcher'
  _InstallLauncher_ || _Say_ 'NOTICE: Optional launcher could not be installed.'
  printf '\n  %s%sINSTALLATION COMPLETE%s — Quick Setup will open for first-time configuration.\n' \
    "$RG_GREEN" "$RG_BOLD" "$RG_RESET"
  # The Quick Setup header clears the terminal. Give users a chance to see
  # the final installation result before leaving the initializing screen.
  _InstallProgressPause_ 3
  exit 0
)

_RequireProbeDependencies_() {
  [ -x "$DIG" ] || { _Fail_ "DNS query tool unavailable: $DIG (install Entware dig)"; return 1; }
  [ -r "$CA_FILE" ] || { _Fail_ "TLS certificate authority bundle unavailable: $CA_FILE"; return 1; }
}

# Match an interrupted transaction to a pool we can still reconstruct.
_TransactionRulelistMatchesPool_() {
  local pool observed expected
  pool="$1"; observed="$2"
  case "$pool" in
    preferred) [ "$observed" = "$(cat "$PREF_RULELIST")" ] ;;
    backup[0-9]*|wanpool[0-9]*)
      expected="$(_BuildBackupRulelist_ "$pool")" || return 1
      [ -n "$expected" ] && [ "$observed" = "$expected" ] ;;
    filtered1|filtered2) _IsPreferredSubsetRulelist_ "$observed" ;;
    *) return 1 ;;
  esac
}

# Restore only a previously enrolled preferred configuration; never overwrite an
# unknown GUI/NVRAM change. Interrupted transaction evidence remains on failures.
_RestorePreferredDNSLocked_() {
  _RequireGatewayRole_ || return 1
  local current preferred source target from_pool to_pool tracked part
  [ -s "$PREF_RULELIST" ] && [ ! -L "$PREF_RULELIST" ] || {
    _Fail_ 'Preferred DNS snapshot unavailable'; return 1; }
  [ "$(_ReadNVRAM_ dnspriv_enable)" = 1 ] && [ "$(_ReadNVRAM_ dnspriv_profile)" = 1 ] || {
    _Fail_ 'DNS Privacy must remain enabled and Strict'; return 1; }
  preferred="$(cat "$PREF_RULELIST")"
  current="$(_ReadWANRulelist_)" || return 1
  if [ -e "$PENDING_TRANSACTION" ]; then
    [ -d "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] || {
      _Fail_ 'Unsafe pending transaction; no WAN write'; return 1; }
    for part in from-pool to-pool from-rulelist to-rulelist; do
      [ -f "$PENDING_TRANSACTION/$part" ] &&
        [ ! -L "$PENDING_TRANSACTION/$part" ] || {
          _Fail_ 'Incomplete or unsafe WAN transaction; no WAN write'; return 1; }
    done
    from_pool="$(cat "$PENDING_TRANSACTION/from-pool")"
    to_pool="$(cat "$PENDING_TRANSACTION/to-pool")"
    source="$(cat "$PENDING_TRANSACTION/from-rulelist")"
    target="$(cat "$PENDING_TRANSACTION/to-rulelist")"
    [ "$from_pool" != "$to_pool" ] && [ -n "$source" ] &&
      [ -n "$target" ] && [ "$source" != "$target" ] &&
      { [ "$current" = "$source" ] || [ "$current" = "$target" ]; } || {
        _Fail_ 'Pending WAN transaction does not match the live WAN state'; return 1; }
    _PrepareProviders_ && _PrepareResolverPools_ &&
      _TransactionRulelistMatchesPool_ "$from_pool" "$source" &&
      _TransactionRulelistMatchesPool_ "$to_pool" "$target" || {
        _Fail_ 'Pending WAN transaction does not match recognized provider pools'; return 1; }
    _Say_ 'Recovering interrupted managed WAN switch to preferred DNS.'
    if [ "$current" != "$preferred" ]; then
      nvram set "dnspriv_rulelist=$preferred" || {
        _MarkDNSRecoveryHold_ 'Manual recovery WAN NVRAM restore failed; journal retained' || :
        return 1;
      }
      _RestartAndVerifyProductionPool_ preferred || {
        _MarkDNSRecoveryHold_ 'Manual recovery could not restore Strict DoT and LAN DNS' || :
        _Fail_ 'Strict DoT/LAN DNS not restored; transaction retained'; return 1;
      }
    elif ! _WaitForProductionPool_ preferred; then
      _RestartAndVerifyProductionPool_ preferred || {
        _MarkDNSRecoveryHold_ 'Manual recovery could not restart Strict DoT and LAN DNS' || :
        _Fail_ 'Strict DoT/LAN DNS not restored; transaction retained'; return 1;
      }
    fi
    [ "$(_ReadWANRulelist_)" = "$preferred" ] && _WaitForProductionPool_ preferred || {
      _MarkDNSRecoveryHold_ 'Manual recovery still unverified; transaction retained' || :
      _Fail_ 'Preferred Strict DoT/LAN DNS not verified; transaction retained'; return 1; }
    _ClearSwitchIntent_ || return 1
    rm -f "$ACTIVE_POOL" "$ACTIVE_RULELIST" "$RECOVERY_HOLD" || return 1
    _WriteBootReport_ 'SAFE - preferred WAN Strict DoT verified' || :
    _Say_ 'Preferred WAN DNS: RESTORED'
    return 0
  fi
  if [ "$current" = "$preferred" ]; then
    # Do not restart an otherwise running production Stubby merely because
    # all upstream resolvers temporarily time out or return wrong answers.
    # An existing recovery hold still demands transaction-grade verification.
    if [ -e "$RECOVERY_HOLD" ] || [ -L "$RECOVERY_HOLD" ]; then
      if ! _WaitForProductionPool_ preferred; then
        _RestartAndVerifyProductionPool_ preferred || return 1
      fi
    else
      _WaitForProductionPool_ preferred monitoring || return 1
    fi
    rm -f "$ACTIVE_POOL" "$ACTIVE_RULELIST" "$RECOVERY_HOLD" || return 1
    _Say_ 'Preferred WAN DNS: already active'
    return 0
  fi
  [ -r "$ACTIVE_POOL" ] && [ -r "$ACTIVE_RULELIST" ] &&
    [ ! -L "$ACTIVE_POOL" ] && [ ! -L "$ACTIVE_RULELIST" ] &&
    [ "$current" = "$(cat "$ACTIVE_RULELIST")" ] || {
      _Fail_ 'Unrecognized WAN configuration; refusing to overwrite external settings'; return 1; }
  tracked="$(cat "$ACTIVE_POOL")"
  case "$tracked" in backup[0-9]*|wanpool[0-9]*|filtered1|filtered2) :;; *) _Fail_ 'Invalid managed backup pool'; return 1;; esac
  _PrepareProviders_ && _PrepareResolverPools_ || return 1
  [ "$(_BuildBackupRulelist_ "$tracked")" = "$current" ] || {
    _Fail_ 'Backup provider configuration differs from enrolled managed state'; return 1; }
  if ! _SwitchDNSPool_ "$tracked" preferred 'manual restore to preferred'; then
    return 1
  fi
  rm -f "$RECOVERY_HOLD" || return 1
  _Say_ 'Preferred WAN DNS: RESTORED'
}

_RestorePreferredDNS_() (
  [ -s "$PREF_RULELIST" ] || { _Fail_ 'Enroll preferred WAN DNS first'; return 1; }
  _ConfirmYesNo_ 'Restore preferred WAN DNS? (May restart Stubby)' || return 1
  if ! _AcquireWANLockForMaintenance_; then
    _Fail_ 'Unable to reserve WAN access for restore'
    return 1
  fi
  trap '_CleanupMaintenanceLocks_' EXIT HUP INT TERM
  _AcquireConfigLock_ || { _Fail_ 'Configuration commit in progress; restore deferred'; return 1; }
  RG_CONFIG_LOCK_ALREADY_HELD=1
  _RestorePreferredDNSLocked_
)



_ShowStatus_() {
  local active current_rulelist excluded address port tls_hostname sync_ok=1
  if ! _SyncPreferredWAN_; then
    sync_ok=0
    _Say_ 'NOTICE: Another DNS operation is active or WAN synchronization is unverified.'
    _Say_ 'Showing read-only status; no synchronization or shared provider-file writes attempted.'
  fi
  if [ "$sync_ok" -eq 1 ]; then
    _PrepareProviders_ || { _Fail_ 'Unable to prepare resolver information'; return 1; }
    _PrepareResolverPools_ || { _Fail_ 'Unable to prepare resolver pools'; return 1; }
  fi
  active="$(_GetActiveWANPool_ 2>/dev/null)" || active='UNKNOWN / EXTERNAL CHANGE'
  if [ "$sync_ok" -eq 0 ]; then
    active="$(_GetWANLockDisplay_ 2>/dev/null)" || active='WAN NOT VERIFIED'
  fi
  _Say_ "$SCRIPT_NAME root=$ROOT SCRIPT_VERSION=$SCRIPT_VERSION SCRIPT_VERSTAG=$SCRIPT_VERSTAG SCRIPT_BRANCH=$SCRIPT_BRANCH"
  _Say_ "Production WAN DoT pool: $active"
  case "$active" in
    filtered1|filtered2)
      # Status is read-only. A failed membership read must not change WAN DNS.
      current_rulelist="$(_ReadWANRulelist_ 2>/dev/null)" || current_rulelist=''
      if [ -n "$current_rulelist" ]; then
        excluded="$(_ListExcludedPreferredDNSMembers_ "$current_rulelist" 2>/dev/null)" || excluded=''
        if [ -n "$excluded" ]; then
          _Say_ 'Currently excluded preferred DNS resolvers:'
          while IFS='|' read -r address port tls_hostname; do
            _Say_ "  address=$address port=$port tls_auth=$tls_hostname"
          done <<EOF_CURRENT_EXCLUSIONS
$excluded
EOF_CURRENT_EXCLUSIONS
        fi
      fi
      ;;
  esac
  _Say_ 'Router-wide mode: all LAN DNS clients retain the existing DNSMasq -> production Stubby path.'
  _Say_ 'Monitor targets do NOT receive domain-specific routing.'
  [ -r "$PREF_RULELIST" ] && _Say_ 'Preferred WAN list captured: yes' || _Say_ 'Preferred WAN list captured: no (run enroll)'
  [ -r "$PREF_RULELIST" ] && _Say_ "Preferred DNS rollback snapshot: $PREF_RULELIST"
  _ReadMonitoringState_
  _Say_ "Failure counter=$failures recovery counter=$recoveries"
  _ShowPolicyStatus_
  _ShowScheduleStatus_
  if [ "$sync_ok" -eq 1 ]; then
    _Say_ 'Available pools:'
    cat "$POOLS"
  else
    _Say_ 'Available pools: deferred until current DNS operation finishes.'
  fi
}



_GetScheduleSpec_() {
  case "$SCHEDULE_INTERVAL_MINUTES" in
    1) printf '* * * * *' ;;
    60) printf '0 * * * *' ;;
    *) printf '*/%s * * * *' "$SCHEDULE_INTERVAL_MINUTES" ;;
  esac
}

_GetScheduleJobCommand_() {
  printf '%s /bin/sh %s/resolvguard.sh scheduled-check >> /tmp/resolvguard/scheduled.log 2>&1' "$(_GetScheduleSpec_)" "$ROOT"
}

_RegisterScheduleCron_() {
  local logfile cron_list
  _RequireGatewayRole_ || return 1
  # Cron opens redirected stdout before the script's own umask executes.
  logfile="$RUNTIME/scheduled.log"
  [ ! -L "$logfile" ] && { [ ! -e "$logfile" ] || [ -f "$logfile" ]; } || {
    _Fail_ 'Unsafe scheduled log path (symlink/non-regular file)'; return 1; }
  if [ ! -e "$logfile" ]; then
    (umask 077; : > "$logfile") || return 1
  fi
  chmod 600 "$logfile" || return 1
  cru a "$SCHEDULE_JOB" "$(_GetScheduleJobCommand_)" || {
    _Fail_ 'Unable to register named Merlin cron job'; return 1; }
  cron_list="$(cru l 2>/dev/null)" || {
    _Fail_ 'Unable to read Merlin cron jobs after registration'; return 1; }
  printf '%s\n' "$cron_list" | grep -F "$SCHEDULE_JOB" >/dev/null || {
    _Fail_ 'Registered cron job could not be verified'; return 1; }
}

# Keep the startup entry as a single, exactly owned line. Reject unknown or
# modified ResolvGuard entries rather than altering other add-ons' hooks.
_StartupHookLine_() {
  printf '%s/resolvguard.sh startup & # RESOLVGUARD STARTUP\n' "$ROOT"
}

_CheckOwnedStartupHook_() {
  local hook line n_line n_tag n_refs
  hook="$HOOK_DIR/services-start"
  [ ! -e "$hook" ] && [ ! -L "$hook" ] && return 0
  [ -f "$hook" ] && [ ! -L "$hook" ] || { _Fail_ 'Unsafe services-start hook'; return 1; }
  line="$(_StartupHookLine_)"
  n_line="$(grep -Fxc "$line" "$hook" || :)"
  n_tag="$(grep -Fc '# RESOLVGUARD STARTUP' "$hook" || :)"
  n_refs="$(grep -Fc "$ROOT/resolvguard.sh startup" "$hook" || :)"
  [ "$n_line" -le 1 ] && [ "$n_tag" -eq "$n_line" ] && [ "$n_refs" -eq "$n_line" ] || {
    _Fail_ 'Unrecognized or duplicate ResolvGuard startup hook'; return 1;
  }
}

_InstallScheduleHook_() {
  local hook staged line success_output
  success_output="${1:-verbose}"
  hook="$HOOK_DIR/services-start"
  _CheckOwnedStartupHook_ || return 1
  [ -d "$HOOK_DIR" ] && [ -w "$HOOK_DIR" ] || { _Fail_ "Hook directory unavailable: $HOOK_DIR"; return 1; }
  line="$(_StartupHookLine_)"
  if [ -f "$hook" ] && grep -Fqx "$line" "$hook"; then
    [ "$success_output" = quiet ] || _Say_ 'Startup hook: already installed'
    return 0
  fi
  staged="$HOOK_DIR/.services-start-resolvguard-$$"
  [ ! -e "$staged" ] && [ ! -L "$staged" ] || return 1
  if [ -f "$hook" ]; then
    cat "$hook" > "$staged" || return 1
  else
    (umask 077; printf '#!/bin/sh\n' > "$staged") || return 1
  fi
  printf '\n%s\n' "$line" >> "$staged" || { rm -f "$staged"; return 1; }
  chmod 755 "$staged" && mv -f "$staged" "$hook" || { rm -f "$staged"; return 1; }
}

_RemoveScheduleHook_() {
  local hook staged line
  hook="$HOOK_DIR/services-start"
  _CheckOwnedStartupHook_ || return 1
  [ -f "$hook" ] || return 0
  line="$(_StartupHookLine_)"
  grep -Fqx "$line" "$hook" || return 0
  staged="$HOOK_DIR/.services-start-uninstall-$$"
  [ ! -e "$staged" ] && [ ! -L "$staged" ] || return 1
  awk -v owned="$line" '$0 != owned {print}' "$hook" > "$staged" || return 1
  chmod 755 "$staged" && mv -f "$staged" "$hook" || { rm -f "$staged"; return 1; }
}

_ShowScheduleStatus_() {
  if [ -r "$SCHEDULE_MARKER" ]; then _Say_ 'Monitoring schedule: ENABLED'
  else _Say_ 'Monitoring schedule: DISABLED (no recurring checks)'; fi
  _Say_ "Interval: $SCHEDULE_INTERVAL_MINUTES minute(s); startup warmup: $BOOT_MIN_UPTIME_SECONDS seconds"
  if [ "$FAST_CONFIRM_SECONDS" -gt 0 ]; then
    _Say_ "Fast failure confirmation: ENABLED (${FAST_CONFIRM_SECONDS}s; scheduled checks only)"
  else
    _Say_ 'Fast failure confirmation: DISABLED'
  fi
  _Say_ "Readiness: NTP and WAN connectivity required"
  if [ -r "$SCHEDULE_MARKER" ]; then
    if [ -f "$HOOK_DIR/services-start" ] && grep -Fqx "$(_StartupHookLine_)" "$HOOK_DIR/services-start"; then
      _Say_ 'Boot hook: installed (services-start)'
    else _Say_ 'WARNING: boot hook missing'; fi
    if cru l 2>/dev/null | grep -F "$SCHEDULE_JOB" >/dev/null; then
      _Say_ "Cron job: registered ($SCHEDULE_JOB)"
    else _Say_ 'WARNING: cron job not currently registered or scheduler is not responding'; fi
  fi
  if [ -r "$BOOT_REPORT" ]; then _Say_ "Last boot reconciliation: $(cat "$BOOT_REPORT")"; fi
  [ ! -e "$PENDING_TRANSACTION" ] || _Say_ "ATTENTION: Interrupted WAN transaction: $PENDING_TRANSACTION"
  [ ! -e "$RECOVERY_HOLD" ] || _Say_ "ATTENTION: $(cat "$RECOVERY_HOLD")"
  if [ ! -r "$SCHEDULE_MARKER" ]; then
    _Say_ 'Operating mode: INACTIVE (scheduled monitoring and automatic switching disabled).'
  elif [ ! -r "$AUTO_FAILOVER_MARKER" ]; then
    _Say_ 'Operating mode: MONITORING ONLY (scheduled checks active; WAN switching disabled).'
  elif _CheckAutomaticFailoverAuthorization_ >/dev/null 2>&1; then
    _Say_ 'Operating mode: AUTOMATIC FAILOVER ENABLED (approved policy).'
  else
    _Say_ 'Operating mode: POLICY SAFETY HOLD (new failovers blocked; managed backup may recover).' 
  fi
}

# A read-only resolver watchdog is useful even if firmware DNSMasq files are
# unavailable or forwarding is temporarily broken. This exemption is ONLY for
# Monitoring Only; it cannot clear a recovery journal or authorize WAN writes.
# Refuse it if the WAN is not EXACTLY the enrolled preferred pool, any managed
# transaction/state/lock remains, or authenticated Stubby identities are wrong.
_AllowMonitoringOnlyWithoutLANForwarding_() {
  [ ! -e "$AUTO_FAILOVER_MARKER" ] && [ ! -L "$AUTO_FAILOVER_MARKER" ] &&
    [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
    [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ] &&
    [ ! -e "$ACTIVE_POOL" ] && [ ! -L "$ACTIVE_POOL" ] &&
    [ ! -e "$ACTIVE_RULELIST" ] && [ ! -L "$ACTIVE_RULELIST" ] &&
    [ ! -e "$PREFERRED_SYNC" ] && [ ! -L "$PREFERRED_SYNC" ] &&
    { [ ! -e "$WAN_LOCK" ] && [ ! -L "$WAN_LOCK" ]; } || {
      # Boot reconciliation now owns WAN_LOCK while validating and clearing
      # recovery state. Permit only that specific owner, never another writer.
      [ "${RG_RECONCILE_WAN_LOCK_HELD:-0}" = 1 ] &&
      [ -d "$WAN_LOCK" ] && [ ! -L "$WAN_LOCK" ] &&
      [ -f "$WAN_LOCK/owner" ] && [ ! -L "$WAN_LOCK/owner" ] &&
      [ "$(cat "$WAN_LOCK/owner" 2>/dev/null || :)" = "$$" ]
    } || return 1
  [ -s "$PREF_RULELIST" ] && [ ! -L "$PREF_RULELIST" ] &&
    [ -s "$PREF_PROVIDERS" ] && [ ! -L "$PREF_PROVIDERS" ] || return 1
  [ "$(_ReadNVRAM_ dnspriv_enable)" = 1 ] &&
    [ "$(_ReadNVRAM_ dnspriv_profile)" = 1 ] &&
    [ "$(_ReadWANRulelist_)" = "$(cat "$PREF_RULELIST")" ] &&
    _VerifyLiveEndpoints_ preferred && _StubbyDaemonRunning_
}

_EnableScheduledMonitoring_() {
  local staged unattended success_output
  _RequireGatewayRole_ || return 1
  unattended="${1:-ask}"
  success_output="${2:-verbose}"
  [ "$ROOT" = "$INSTALL_ROOT" ] || { _Fail_ 'Enable scheduler only from installed add-on directory'; return 1; }
  _SyncPreferredWAN_ || return 1
  _ValidateConfiguration_ >/dev/null || return 1
  _RequireProbeDependencies_ || return 1
  [ -r "$PREF_RULELIST" ] && [ -r "$PREF_PROVIDERS" ] || {
      _Fail_ 'Enroll preferred WAN DNS before scheduling'; return 1; }
  _CheckOwnedStartupHook_ || return 1
  [ -d "$HOOK_DIR" ] && [ -w "$HOOK_DIR" ] || { _Fail_ "Hook directory unavailable: $HOOK_DIR"; return 1; }
  [ "$(_ReadNVRAM_ dnspriv_enable)" = 1 ] && [ "$(_ReadNVRAM_ dnspriv_profile)" = 1 ] &&
    _IsStrictProductionDoT_ || { _Fail_ 'Strict authenticated production DoT required before scheduling'; return 1; }
  [ "$(_GetActiveWANPool_ 2>/dev/null)" = preferred ] || {
    _Fail_ 'First enable requires enrolled preferred WAN pool active'; return 1; }
  if ! _ReconcileBootState_ quiet; then
    # No recovery evidence may be cleared by this path. Monitoring Only
    # continues checking individual authenticated DoT endpoints, but WAN writes
    # remain prohibited until the DNSMasq forwarding proof passes normally.
    if _AllowMonitoringOnlyWithoutLANForwarding_; then
      _WriteBootReport_ 'MONITORING ONLY - Strict DoT verified; LAN forwarding unverified; automatic switching prohibited' || :
      _Say_ 'WARNING: LAN DNS forwarding unverified; monitoring only.'
    else
      _Fail_ 'Boot/recovery state not verified; monitoring cannot safely start'
      return 1
    fi
  fi
  [ "$(_ReadNVRAM_ jffs2_scripts)" = 1 ] || {
    _Fail_ 'Enable JFFS custom scripts in Merlin Administration -> System first'; return 1; }
  if [ "$unattended" != confirmed ] && [ ! -r "$SCHEDULE_MARKER" ]; then
    _ConfirmYesNo_ 'Enable recurring DNS monitoring?' || return 1
  fi
  mkdir -p "$STATE_DIR" || return 1
  if [ -e "$SCHEDULE_MARKER" ]; then
    _InstallScheduleHook_ quiet && _RegisterScheduleCron_ || {
      _Fail_ 'Unable to verify existing monitoring schedule'; return 1; }
  else
    _InstallScheduleHook_ quiet || return 1
    if ! _RegisterScheduleCron_; then
      cru d "$SCHEDULE_JOB" >/dev/null 2>&1 || :
      # Leave the shared startup hook intact if cron fails.
      _Fail_ 'Monitoring was not enabled because cron registration failed'
      return 1
    fi
    staged="$SCHEDULE_MARKER.new.$$"
    if ! (umask 077; printf 'enabled\n' > "$staged") ||
       ! mv "$staged" "$SCHEDULE_MARKER"; then
      rm -f "$staged"
      cru d "$SCHEDULE_JOB" >/dev/null 2>&1 || :
      # The shared startup hook is independent of monitoring enrollment.
      _Fail_ 'Monitoring authorization could not be saved'; return 1
    fi
  fi
  # Preserve syslog event wording for diagnostics/consumers; shorten only CLI output.
  _LogEvent_ notice 'DNS MONITORING ENABLED: recurring health checks scheduled' >/dev/null
  [ "$success_output" = quiet ] || _Say_ "DNS monitoring: ON (every $SCHEDULE_INTERVAL_MINUTES min)"
}

_EnableAutomaticFailover_() {
  local approval_status staged view
  _RequireGatewayRole_ || return 1
  view="${1:-detail}"
  if _RecursiveUnboundProduction_; then
    _Fail_ 'WAN failover is disabled in recursive Unbound mode. Use Monitoring Only or enable Unbound Manager Integrate with Stubby.'
    return 1
  fi
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -e "$RECOVERY_HOLD" ] || {
    _Fail_ 'Unresolved recovery state; automatic switching blocked'; return 1; }
  _SyncPreferredWAN_ || return 1
  _ValidateConfiguration_ >/dev/null || return 1
  [ -r "$PREF_RULELIST" ] && [ -r "$PREF_PROVIDERS" ] || {
    _Fail_ 'Enroll preferred WAN DNS first'; return 1; }
  [ "$(_GetActiveWANPool_ 2>/dev/null)" = preferred ] || {
    _Fail_ 'Automatic switching requires preferred WAN DNS active'; return 1; }
  # Establish eligibility before requesting operator consent. The hard
  # forwarding guard runs AFTER consent but BEFORE any scheduler/automatic
  # authorization: a user who declines should not see a failed WAN-write
  # safety check merely because a firmware DNSMasq artifact is unavailable.
  _PrepareProviders_ && _PrepareResolverPools_ || return 1
  if ! awk -F'|' '$1 ~ /^(backup|wanpool)[0-9]+$/ {found=1} END{exit !found}' "$POOLS"; then
    _Fail_ 'Configure at least two distinct WAN provider groups or an independent backup for automatic failover'
    return 1
  fi
  # Outside Quick Setup, present the same security disclosure before consent.
  # A warning already acknowledged in this wizard is not shown a second time.
  _ShowDNSMasqScopedSetupWarning_

  if ! approval_status="$(_GetPolicyApprovalState_)"; then
    if [ "$view" = web ]; then
      _Fail_ "Review and approve the current policy before enabling automatic failover: $approval_status"
      return 1
    fi
    if [ "$view" != quick ]; then
      _Say_ "DNS policy approval required: $approval_status"
    fi
    _ApprovePolicy_ 'Approve policy and enable automatic failover?' "$view" || return 1
  else
    _CheckPolicyAuthorization_ || return 1
    if [ "$view" != web ]; then
      _ConfirmYesNo_ 'Enable automatic WAN DNS failover?' || return 1
    fi
  fi
  _CheckPolicyAuthorization_ || return 1
  # Consent is not authorization to write. Strict forwarding/service ownership
  # remains a mandatory fail-closed gate for automatic WAN switching.
  # This must precede both scheduler and automatic-switch marker creation.
  _CheckLiveSwitchSafety_ || return 1
  _EnableScheduledMonitoring_ confirmed quiet || return 1
  if ! _AcquireWANLock_; then
    _Fail_ 'Another DNS operation is active; automatic authorization deferred'; return 1
  fi
  (
    trap '_ReleaseWANLock_ >/dev/null 2>&1 || :' EXIT HUP INT TERM
    [ ! -e "$PENDING_TRANSACTION" ] && [ ! -e "$RECOVERY_HOLD" ] &&
      [ "$(_GetActiveWANPool_ 2>/dev/null)" = preferred ] &&
      ! _RecursiveUnboundProduction_ && _CheckPolicyAuthorization_ || {
        _Fail_ 'WAN/policy or Unbound mode changed during authorization'; exit 1; }
    [ ! -L "$AUTO_FAILOVER_MARKER" ] || { _Fail_ 'Unsafe authorization marker'; exit 1; }
    failures=0; recoveries=0
    _WriteMonitoringState_ || { _Fail_ 'Unable to reset monitoring counters'; exit 1; }
    if [ ! -e "$AUTO_FAILOVER_MARKER" ]; then
      staged="$AUTO_FAILOVER_MARKER.new.$$"
      (umask 077; printf 'authorized\n' > "$staged") &&
        mv "$staged" "$AUTO_FAILOVER_MARKER" || {
          rm -f "$staged"; _Fail_ 'Unable to authorize automatic WAN switching'; exit 1; }
    fi
  ) || return 1
  _LogEvent_ notice 'AUTOMATIC FAILOVER ENABLED: approved DNS policy; scheduled health checks active' >/dev/null
  _Say_ "Automatic failover: ON (monitoring every $SCHEDULE_INTERVAL_MINUTES min)"
}

_DisableAutomaticFailover_() {
  if [ ! -e "$AUTO_FAILOVER_MARKER" ]; then
    _Say_ 'Automatic failover: already OFF'; return 0
  fi
  if [ "${1:-}" != web ]; then
    _ConfirmYesNo_ 'Disable automatic DNS switching (keep monitoring)?' || return 1
  fi
  [ ! -L "$AUTO_FAILOVER_MARKER" ] || { _Fail_ 'Unsafe authorization marker'; return 1; }
  rm -f "$AUTO_FAILOVER_MARKER" || return 1
  # Re-entering Monitoring Only is a new state transition for event history.
  rm -f "$RUNTIME/switching-mode-notice" || :
  _LogEvent_ notice 'MONITORING ONLY: automatic WAN switching disabled; scheduled checks retained' >/dev/null
  _Say_ 'Automatic failover: OFF (monitoring remains ON)'
  [ "$(_GetActiveWANPool_ 2>/dev/null || :)" = preferred ] ||
    _Say_ 'WARNING: WAN uses an alternate pool; restore preferred DNS manually if needed.'
}

_DisableScheduledMonitoring_() {
  local success_output
  success_output="${1:-verbose}"
  cru d "$SCHEDULE_JOB" >/dev/null 2>&1 || :
  if ! cru l > "$RUNTIME/cron-list-$$" 2>/dev/null; then
    rm -f "$RUNTIME/cron-list-$$"
    [ ! -e "$SCHEDULE_MARKER" ] || {
      _Fail_ 'Cannot verify removal of scheduled job'; return 1; }
  else
    if grep -F "$SCHEDULE_JOB" "$RUNTIME/cron-list-$$" >/dev/null; then
      rm -f "$RUNTIME/cron-list-$$"
      _Fail_ 'Unable to remove ResolvGuard cron job; schedule remains enabled'; return 1
    fi
    rm -f "$RUNTIME/cron-list-$$"
  fi
  # The services-start callback also restores the WebUI after reboot.
  # Do not delete it when DNS monitoring is disabled. Uninstall owns cleanup.
  rm -f "$SCHEDULE_MARKER" "$AUTO_FAILOVER_MARKER" || return 1
  rm -f "$RUNTIME/switching-mode-notice" || :
  _LogEvent_ notice 'DNS MONITORING DISABLED: scheduler and automatic switching authorization removed' >/dev/null
  # Monitoring is OFF, so there will be no next scheduled cycle to refresh the
  # dashboard. Publish the new operating mode once using existing observations
  # (no new DNS probes, WAN writes, or recurring status job).
  if [ -f "$ROOT/ResolvGuard.asp" ] && [ ! -L "$ROOT/ResolvGuard.asp" ]; then
    _RGWebUI_ publish >/dev/null 2>&1 || :
  fi
  [ "$success_output" = quiet ] || _Say_ 'DNS monitoring: OFF (automatic failover OFF)'
}

# Refuse scheduled switching until clock, startup warmup and WAN are ready.
_CheckBootReadiness_() {
  local nowyear ntp up wan0 wan1 wan
  nowyear="$(date -u +%Y 2>/dev/null || :)"
  case "$nowyear" in ''|*[!0-9]*) _Say_ 'SKIP: system clock not ready'; return 1;; esac
  [ "$nowyear" -ge 2024 ] || { _Say_ 'SKIP: system clock not synchronized'; return 1; }
  if [ -r /proc/uptime ]; then
    up="$(awk '{split($1,a,".");print a[1]}' /proc/uptime)"
    case "$up" in ''|*[!0-9]*) _Say_ 'SKIP: cannot determine uptime'; return 1;; esac
    [ "$up" -ge "$BOOT_MIN_UPTIME_SECONDS" ] || {
      _Say_ 'SKIP: router still in post-boot warmup'; return 1; }
  fi
  ntp="$(_ReadNVRAM_ ntp_ready 2>/dev/null || :)"
  [ "$ntp" = 1 ] || { _Say_ "SKIP: NTP not confirmed ready (ntp_ready=${ntp:-unset})"; return 1; }
  wan0="$(_ReadNVRAM_ wan0_state_t 2>/dev/null || :)"
  wan1="$(_ReadNVRAM_ wan1_state_t 2>/dev/null || :)"
  wan="$(_ReadNVRAM_ wan_state_t 2>/dev/null || :)"
  [ "$wan0" = 2 ] || [ "$wan1" = 2 ] || [ "$wan" = 2 ] || {
    _Say_ 'SKIP: no Merlin WAN interface reports connected (state 2)'; return 1;
  }
}

_WriteBootReport_() {
  mkdir -p "$STATE_DIR" || return 1
  # Avoid writing the same value to JFFS every cron tick (flash wear).
  if [ -r "$BOOT_REPORT" ] && [ "$(cat "$BOOT_REPORT")" = "$1" ]; then return 0; fi
  (umask 077; printf '%s\n' "$1" > "$BOOT_REPORT.new.$$") &&
    mv "$BOOT_REPORT.new.$$" "$BOOT_REPORT"
}

# Reconciliation may clear an interrupted journal or managed WAN ownership.
# Serialize the ENTIRE inspection and cleanup with the WAN switching lock,
# not just an initial best-effort lock check (which leaves a TOCTOU window).
# This function runs in a subshell so its EXIT trap cannot replace a caller's.
_ReconcileBootState_() (
  local current preferred tracked expected source target from_pool to_pool part readiness_mode success_output
  _RequireGatewayRole_ || return 1
  success_output="${1:-verbose}"
  [ -r "$PREF_RULELIST" ] || { _Say_ 'BOOT: not enrolled; no changes'; return 1; }
  if ! _AcquireWANLock_; then
    _WriteBootReport_ 'SKIPPED - active/unknown DNS operation holds WAN lock' || :
    _Say_ 'BOOT: WAN operation lock exists; no action'; return 1
  fi
  RG_RECONCILE_WAN_LOCK_HELD=1
  trap '_ReleaseWANLock_ >/dev/null 2>&1 || :' EXIT HUP INT TERM
  # A dangling journal symlink has -e=false despite being an unsafe path.
  # Never follow, clear, or silently ignore symlinked recovery/ownership state,
  # including when the live WAN appears to be a valid managed backup.
  if [ -L "$PENDING_TRANSACTION" ] || [ -L "$RECOVERY_HOLD" ] ||
     [ -L "$ACTIVE_POOL" ] || [ -L "$ACTIVE_RULELIST" ]; then
    _WriteBootReport_ 'BLOCKED - unsafe recovery or managed ownership symlink' || :
    _Say_ 'BOOT SAFETY HOLD: unsafe recovery or managed ownership symlink; evidence retained.'
    return 1
  fi
  # Reconcile a verified external ASUS change first. A temporarily unsettled
  # Stubby file can be retried by the next scheduled check without WAN writes.
  if [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
     [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ]; then
    if ! _SyncPreferredWANLocked_; then
      _WriteBootReport_ 'WAIT/BLOCKED - external WAN synchronization not verified' || :
      _Say_ 'BOOT: WAN DNS synchronization not verified; no WAN writes.'
      return 1
    fi
  fi
  current="$(_ReadWANRulelist_)" || return 1
  preferred="$(cat "$PREF_RULELIST")"
  if [ "$current" = "$preferred" ]; then
    # Recursive Unbound owns LAN DNS, so the direct DNSMasq -> Stubby
    # readiness test does not describe this production path. Only bypass that
    # test for a clean, read-only Monitoring Only state with independently
    # verified Strict DoT endpoint identities. Never clear a journal/hold or
    # permit an automatic WAN write through this exception.
    if _RecursiveUnboundProduction_ &&
       [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
       [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ]; then
      if _AllowMonitoringOnlyWithoutLANForwarding_; then
        _WriteBootReport_ 'MONITORING ONLY - recursive Unbound owns LAN DNS; external DoT checks separate; WAN switching disabled' || :
        [ "$success_output" = quiet ] ||
          _Say_ 'BOOT: recursive Unbound owns LAN DNS; external DoT monitoring ready; WAN switching disabled.'
        return 0
      fi
      _WriteBootReport_ 'WAIT - recursive Unbound Monitoring Only prerequisites not verified; no WAN writes' || :
      _Say_ 'BOOT: recursive Unbound detected; Monitoring Only prerequisites unverified; no WAN writes.'
      return 1
    fi
    # Do not clear a journal or recovery hold based only on matching NVRAM/YAML.
    # This was a confirmed safety gap during the November 11 Stubby outage.
    if [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
       [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ]; then
      readiness_mode=monitoring
    else
      readiness_mode=transaction
    fi
    if ! _WaitForProductionPool_ preferred "$readiness_mode" "$success_output"; then
      _WriteBootReport_ 'WAIT - preferred configuration present; Strict DoT infrastructure not verified' || :
      _Say_ 'BOOT: preferred settings present, but operational DNS unverified; state retained'
      return 1
    fi
    if [ -e "$PENDING_TRANSACTION" ] || [ -L "$PENDING_TRANSACTION" ]; then
      [ -d "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] || {
        _WriteBootReport_ 'BLOCKED - unsafe pending transaction path' || :; return 1;
      }
      for part in from-pool to-pool from-rulelist to-rulelist; do
        [ -f "$PENDING_TRANSACTION/$part" ] && [ ! -L "$PENDING_TRANSACTION/$part" ] || {
          _WriteBootReport_ 'BLOCKED - incomplete pending WAN transaction' || :; return 1;
        }
      done
      source="$(cat "$PENDING_TRANSACTION/from-rulelist")"
      target="$(cat "$PENDING_TRANSACTION/to-rulelist")"
      from_pool="$(cat "$PENDING_TRANSACTION/from-pool")"
      to_pool="$(cat "$PENDING_TRANSACTION/to-pool")"
      [ "$from_pool" != "$to_pool" ] && [ -n "$source" ] &&
        [ -n "$target" ] && [ "$source" != "$target" ] &&
        { [ "$current" = "$source" ] || [ "$current" = "$target" ]; } &&
        _PrepareProviders_ && _PrepareResolverPools_ &&
        _TransactionRulelistMatchesPool_ "$from_pool" "$source" &&
        _TransactionRulelistMatchesPool_ "$to_pool" "$target" || {
          _WriteBootReport_ 'BLOCKED - unrecognized pending WAN transaction' || :
          _Say_ 'BOOT SAFETY HOLD: invalid transaction; evidence retained'; return 1
        }
      _ClearSwitchIntent_ || return 1
    fi
    rm -f "$ACTIVE_POOL" "$ACTIVE_RULELIST" "$RECOVERY_HOLD" || return 1
    _WriteBootReport_ 'SAFE - preferred Strict DoT infrastructure verified; upstreams monitored separately' || :
    [ "$success_output" = quiet ] || _Say_ 'BOOT: verified preferred Strict DoT infrastructure; upstream health handled by monitoring; stale temporary state cleared.'
    return 0
  fi
  if [ ! -e "$PENDING_TRANSACTION" ] &&
     [ -r "$ACTIVE_POOL" ] && [ -r "$ACTIVE_RULELIST" ] &&
     [ "$current" = "$(cat "$ACTIVE_RULELIST")" ]; then
    tracked="$(cat "$ACTIVE_POOL")"
    _PrepareProviders_ && _PrepareResolverPools_ || return 1
    if [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ]; then
      readiness_mode=monitoring
    else
      readiness_mode=transaction
    fi
    if _WaitForProductionPool_ "$tracked" "$readiness_mode" "$success_output"; then
      rm -f "$RECOVERY_HOLD"
      _WriteBootReport_ "SAFE - managed backup pool $tracked verified" || :
      [ "$success_output" = quiet ] || _Say_ "BOOT: verified tracked backup pool $tracked; monitoring can resume."
      return 0
    fi
  fi
  if [ -e "$PENDING_TRANSACTION" ]; then
    expected='interrupted WAN transaction'
  else expected='unrecognized WAN change or unverified backup'; fi
  (umask 077; printf '%s\n' "$expected" > "$RECOVERY_HOLD") || :
  _WriteBootReport_ "BLOCKED - $expected" || :
  _Say_ "BOOT SAFETY HOLD: $expected; no WAN settings changed."
  _Say_ "Manual restore: sh $ROOT/resolvguard.sh restore"
  return 1
)


# RESOLVGUARD WEBUI SERVICE EVENT BEGIN
# One owned firmware hook for all authenticated WebUI actions. Exact allowlist:
# unrelated Merlin/addon service events never enter ResolvGuard. The migration
# recognizes only the three original owned lines; unknown edits fail closed.
_RGServiceHookLine_() {
  printf '%s\n' 'case "$1:$2" in start:ResolvGuardManualCheck|start:ResolvGuardCfg|start:ResolvGuardDNSSEC) /jffs/addons/ResolvGuard.d/resolvguard.sh service-event "$@" & ;; esac # RESOLVGUARD'
}
_RGServiceHookLegacyLines_() {
  printf '%s\n' \
    'case "$1:$2" in start:ResolvGuardManualCheck) /jffs/addons/ResolvGuard.d/resolvguard.sh webui manual-run & ;; esac # RESOLVGUARD MANUAL' \
    'case "$1:$2" in start:ResolvGuardCfg) /jffs/addons/ResolvGuard.d/resolvguard.sh webui config-run & ;; esac # RESOLVGUARD CONFIG' \
    'case "$1:$2" in start:ResolvGuardDNSSEC) /jffs/addons/ResolvGuard.d/resolvguard.sh webui dnssec-run & ;; esac # RESOLVGUARD DNSSEC'
}
# Detect both duplicates and collisions (including edited previous hooks) before
# *any* modification. Do not remove lines by substring or by marker alone.
_RGServiceHookAudit_() {
  local path new old1 old2 old3
  path="$1"; new="$(_RGServiceHookLine_)"
  old1=$(_RGServiceHookLegacyLines_ | sed -n '1p')
  old2=$(_RGServiceHookLegacyLines_ | sed -n '2p')
  old3=$(_RGServiceHookLegacyLines_ | sed -n '3p')
  [ -f "$path" ] && [ ! -L "$path" ] || return 1
  awk -v new="$new" -v a="$old1" -v b="$old2" -v c="$old3" '
    $0==new {n++;next}
    $0==a {i++;next}
    $0==b {j++;next}
    $0==c {k++;next}
    index($0,"ResolvGuardManualCheck") ||
    index($0,"ResolvGuardCfg") ||
    index($0,"ResolvGuardDNSSEC") ||
    index($0,"# RESOLVGUARD") ||
    index($0,"/jffs/addons/ResolvGuard.d/resolvguard.sh service-event") {bad=1}
    END {if (bad || n>1 || i>1 || j>1 || k>1) exit 1;
         printf "%d|%d|%d|%d\n",n+0,i+0,j+0,k+0}
  ' "$path"
}
_RGServiceHookCurrent_() {
  local counts
  [ -f /jffs/scripts/service-event ] && [ ! -L /jffs/scripts/service-event ] || return 1
  counts=$(_RGServiceHookAudit_ /jffs/scripts/service-event) || return 1
  [ "$counts" = '1|0|0|0' ]
}
_RGServiceHookUpdate_() (
  umask 077
  action="$1"
  case "$action" in install|remove) : ;; *) return 2 ;; esac
  [ "$ROOT" = "$INSTALL_ROOT" ] || { _Fail_ 'Service hook only managed by installed ResolvGuard'; exit 1; }
  hook=/jffs/scripts/service-event
  lock=/tmp/addonwebui.lock
  [ -d /jffs/scripts ] && [ ! -L /jffs/scripts ] || exit 1
  [ ! -L "$hook" ] && { [ ! -e "$hook" ] || [ -f "$hook" ]; } || exit 1
  [ ! -L "$lock" ] && { [ ! -e "$lock" ] || [ -f "$lock" ]; } || exit 1
  exec 9> "$lock" && flock -x 9 || exit 1
  # Recheck after taking the shared MerlinAU-compatible edit lock.
  [ ! -L "$hook" ] && { [ ! -e "$hook" ] || [ -f "$hook" ]; } || exit 1
  if [ -f "$hook" ]; then
    counts=$(_RGServiceHookAudit_ "$hook") || {
      _Fail_ 'Unknown or duplicate ResolvGuard service-event hook; unchanged'; exit 1;
    }
  else counts='0|0|0|0'; fi
  case "$action:$counts" in
    install:1\|0\|0\|0|remove:0\|0\|0\|0) exit 0 ;;
  esac
  new="$(_RGServiceHookLine_)"
  old1=$(_RGServiceHookLegacyLines_ | sed -n '1p')
  old2=$(_RGServiceHookLegacyLines_ | sed -n '2p')
  old3=$(_RGServiceHookLegacyLines_ | sed -n '3p')
  stage=/jffs/scripts/.service-event-resolvguard-$$
  [ ! -e "$stage" ] && [ ! -L "$stage" ] || exit 1
  trap 'rm -f "$stage"' EXIT
  if [ -f "$hook" ]; then
    # Discard only exact owned versions; copy everything else byte-for-byte
    # at the line level, retaining existing unrelated addon actions.
    awk -v n="$new" -v a="$old1" -v b="$old2" -v c="$old3" \
      '$0!=n && $0!=a && $0!=b && $0!=c {print}' "$hook" > "$stage" || exit 1
  else
    printf '#!/bin/sh\n' > "$stage" || exit 1
  fi
  if [ "$action" = install ]; then printf '%s\n' "$new" >> "$stage" || exit 1; fi
  sh -n "$stage" && chmod 755 "$stage" || exit 1
  [ ! -L "$hook" ] && { [ ! -e "$hook" ] || [ -f "$hook" ]; } || exit 1
  mv -f "$stage" "$hook" || exit 1
)
_RGServiceEvent_() {
  # Firmware passes: start, <authenticated service event>. Any unknown event
  # is ignored, not reinterpreted as an arbitrary ResolvGuard CLI command.
  case "${1:-}:${2:-}" in
    start:ResolvGuardManualCheck) _RGManual_ run ;;
    start:ResolvGuardCfg) _RGWebConfig_ apply ;;
    start:ResolvGuardDNSSEC) _RGWebDNSSEC_ run ;;
    *) return 0 ;;
  esac
}
# RESOLVGUARD WEBUI SERVICE EVENT END

# RESOLVGUARD WEBUI MANUAL CHECK BEGIN
# Manual WebUI checks reuse the policy/authenticated-DoT probe engine but never
# the DNS health watchdog/failover state machine. All work runs in subshells.
_RGManual_() (
  umask 077
  RG_M_DATA="${RUNTIME}/webui"

  message() { printf '%s\n' "ResolvGuard WebUI manual: $*" >&2; }
  quote() {
    printf '%s' "$1" | LC_ALL=C awk '
      BEGIN{printf "\""}
      {
        if(NR>1)printf "\\n"
        for(i=1;i<=length($0);i++) {
          c=substr($0,i,1)
          if(c=="\\")printf "\\\\"
          else if(c=="\"")printf "\\\""
          else if(c==sprintf("%c",9))printf "\\t"
          else if(c==sprintf("%c",13))printf "\\r"
          else if(c=="<")printf "\\u003c"
          else if(c==">")printf "\\u003e"
          else if(c=="&")printf "\\u0026"
          else printf "%s",c
        }
      }
      END{printf "\""}
    '
  }
  epoch() { date +%s 2>/dev/null || printf '0'; }
  atomic() {
    # All published documents are bounded, validated JSON in volatile /tmp.
    [ -d "$RG_M_DATA" ] && [ ! -L "$RG_M_DATA" ] || return 1
    [ ! -L "$RG_M_DATA/manual.htm" ] || return 1
    staged="$RG_M_DATA/.manual-$$.new"
    [ ! -e "$staged" ] && [ ! -L "$staged" ] || return 1
    cat > "$staged" && mv -f "$staged" "$RG_M_DATA/manual.htm"
  }
  error_result() {
    completed=$(epoch)
    {
      printf '{"schema":1,"requestId":';quote "$RG_M_ID"
      printf ',"status":"error","startedEpoch":%s,"completedEpoch":%s,"message":' "$RG_M_STARTED" "$completed"
      quote "$1"
      printf ',"checks":[],"resolvers":[]}\n'
    } | atomic
    message "$1"
    return 1
  }
  run() {
    [ "$ROOT" = /jffs/addons/ResolvGuard.d ] || { message 'not running from installed add-on';return 1; }
    [ -d "$RUNTIME" ] && [ ! -L "$RUNTIME" ] || { message 'runtime directory unavailable';return 1; }
    if [ -e "$RG_M_DATA" ] && { [ -L "$RG_M_DATA" ] || [ ! -d "$RG_M_DATA" ]; }; then
      message 'unsafe WebUI runtime directory';return 1
    fi
    mkdir -p "$RG_M_DATA" || return 1
    chmod 700 "$RG_M_DATA" || :
    [ ! -L "$RG_M_DATA/manual.lock" ] || return 1
    exec 7> "$RG_M_DATA/manual.lock" || return 1
    if ! flock -n 7; then
      message 'manual health check already running; request ignored'
      return 1
    fi
    RG_M_STARTED=$(epoch)
    RG_M_ID="${RG_M_STARTED}-$$"
    { printf '{"schema":1,"requestId":';quote "$RG_M_ID"
      printf ',"status":"running","startedEpoch":%s,"completedEpoch":0,"message":"Direct authenticated DoT policy probes running","checks":[],"resolvers":[]}\n' "$RG_M_STARTED"
    } | atomic || return 1

    RG_INSPECT_CONFIG_HELD=0
    RG_INSPECT_DIR=''
    trap '_CleanupInspectorSession_' EXIT HUP INT TERM
    _RequireProbeDependencies_ >/dev/null 2>&1 || { error_result 'Authenticated DoT probe dependency unavailable'; return 1; }
    attempt=0
    until _AcquireConfigLock_; do
      attempt=$((attempt+1))
      [ "$attempt" -lt 6 ] || { error_result 'Configuration busy; manual check deferred';return 1; }
      sleep 1
    done
    RG_INSPECT_CONFIG_HELD=1
    [ ! -L "$RUNTIME/inspectors" ] || { error_result 'Unsafe inspector directory';return 1; }
    mkdir -p "$RUNTIME/inspectors" || { error_result 'Unable to prepare inspector directory';return 1; }
    RG_INSPECT_DIR="$RUNTIME/inspectors/$$"
    [ ! -e "$RG_INSPECT_DIR" ] && [ ! -L "$RG_INSPECT_DIR" ] && mkdir "$RG_INSPECT_DIR" || {
      error_result 'Unable to reserve inspector session';return 1;
    }
    PROVIDERS="$RG_INSPECT_DIR/providers.tsv"
    _ValidateConfiguration_ >/dev/null 2>&1 || { error_result 'Current DNS monitoring policy/configuration failed validation';return 1; }
    [ -f "$CHECKS" ] && [ ! -L "$CHECKS" ] && cp "$CHECKS" "$RG_INSPECT_DIR/checks.tsv" || {
      error_result 'Unable to snapshot the approved DNS checks';return 1;
    }
    if ! _ReleaseConfigLock_; then
      error_result 'Could not release configuration admission lock';return 1
    fi
    RG_INSPECT_CONFIG_HELD=0

    RG_HEALTH_COLOR_ENABLED=0
    RG_HEALTH_SHOW_RESOLVERS=0
    outcomes="$RG_INSPECT_DIR/outcomes.tsv"
    : > "$outcomes" || { error_result 'Unable to create check results';return 1; }
    passed=0;failed=0
    while IFS='|' read -r id ip tls port extra; do
      [ -n "$id" ] || continue
      while IFS='|' read -r name typ rcode count expected extra; do
        case "$name" in ''|\#*) continue;; esac
        # Each call is read-only and authenticates the exact configured TLS peer.
        details=$(_ProbeDNSRecord_ "$id" "$name" "$typ" "$rcode" "$count" "$expected" 2>&1)
        rc=$?
        details=$(printf '%s' "$details" | tr '\n|' '  ' | cut -c 1-360)
        if [ "$rc" -eq 0 ]; then result=PASS;passed=$((passed+1))
        else result=FAIL;failed=$((failed+1)); fi
        printf '%s|%s|%s|%s|%s\n' "$id" "$name" "$typ" "$result" "$details" >> "$outcomes" || {
          error_result 'Unable to save the check details';return 1;
        }
      done < "$RG_INSPECT_DIR/checks.tsv"
    done < "$PROVIDERS"
    [ $((passed+failed)) -gt 0 ] || { error_result 'No DNS policy observations were completed';return 1; }
    complete=$(epoch)
    {
      printf '{"schema":1,"requestId":';quote "$RG_M_ID"
      printf ',"status":"complete","startedEpoch":%s,"completedEpoch":%s' "$RG_M_STARTED" "$complete"
      printf ',"passed":%s,"failed":%s,"checks":[' "$passed" "$failed"
      sep=''
      while IFS='|' read -r id name typ result details; do
        printf '%s{"id":' "$sep";quote "$id"
        printf ',"hostname":';quote "$name"
        printf ',"type":';quote "$typ"
        printf ',"result":';quote "$result"
        printf ',"detail":';quote "$details"
        printf '}'
        sep=,
      done < "$outcomes"
      printf '],"resolvers":['
      sep=''
      while IFS='|' read -r id ip tls port extra; do
        counts=$(awk -F'|' -v key="$id" '$1==key {if($4=="PASS")p++;else if($4=="FAIL")f++} END{printf "%d|%d",p+0,f+0}' "$outcomes")
        good=${counts%%|*};bad=${counts#*|}
        printf '%s{"id":' "$sep";quote "$id"
        printf ',"ip":';quote "$ip"
        printf ',"tls":';quote "$tls"
        printf ',"port":';quote "$port"
        printf ',"passed":%s,"failed":%s}' "$good" "$bad"
        sep=,
      done < "$PROVIDERS"
      printf ']}\n'
    } | atomic || { error_result 'Unable to atomically publish manual results';return 1; }
    return 0
  }
  case "${1:-}" in
    run) run ;;
    status) [ -f "$RG_M_DATA/manual.htm" ] && [ ! -L "$RG_M_DATA/manual.htm" ] && cat "$RG_M_DATA/manual.htm" || { message 'no manual health check result yet';return 1; } ;;
    *) message 'Usage: webui [manual-run|manual-status]';return 2 ;;
  esac
)
# RESOLVGUARD WEBUI MANUAL CHECK END
# RESOLVGUARD WEBUI DNSSEC DIAGNOSTICS BEGIN
# Distinct on-demand authenticated service action and RAM-only JSON feed.
# Does not invoke scheduled policy checks, state changes or failover functions.
_RGWebDNSSEC_() (
  umask 077
  RG_D_DATA="$RUNTIME/webui"
  message() { printf '%s\n' "ResolvGuard WebUI DNSSEC: $*" >&2; }
  quote() {
    printf '%s' "$1" | LC_ALL=C awk '
      BEGIN{printf "\""}
      {
        if(NR>1)printf "\\n"
        for(i=1;i<=length($0);i++) {
          c=substr($0,i,1)
          if(c=="\\")printf "\\\\"
          else if(c=="\"")printf "\\\""
          else if(c==sprintf("%c",9))printf "\\t"
          else if(c==sprintf("%c",13))printf "\\r"
          else if(c=="<")printf "\\u003c"
          else if(c==">")printf "\\u003e"
          else if(c=="&")printf "\\u0026"
          else printf "%s",c
        }
      }
      END{printf "\""}
    '
  }
  epoch() { date +%s 2>/dev/null || printf '0'; }
  atomic() {
    [ -d "$RG_D_DATA" ] && [ ! -L "$RG_D_DATA" ] || return 1
    [ ! -L "$RG_D_DATA/dnssec.htm" ] || return 1
    rg_stage="$RG_D_DATA/.dnssec-$$.new"
    [ ! -e "$rg_stage" ] && [ ! -L "$rg_stage" ] || return 1
    cat > "$rg_stage" && mv -f "$rg_stage" "$RG_D_DATA/dnssec.htm"
  }
  error_result() {
    rg_done=$(epoch)
    {
      printf '{"schema":1,"kind":"dnssec","requestId":'; quote "$RG_D_ID"
      printf ',"status":"error","startedEpoch":%s,"completedEpoch":%s,"message":' "$RG_D_STARTED" "$rg_done"
      quote "$1"
      printf ',"passed":0,"failed":0,"inconclusive":0,"checks":[],"resolvers":[]}\n'
    } | atomic
    message "$1"
    return 1
  }
  run() {
    [ "$ROOT" = /jffs/addons/ResolvGuard.d ] || { message 'not running from installed add-on'; return 1; }
    [ -d "$RUNTIME" ] && [ ! -L "$RUNTIME" ] || { message 'runtime unavailable'; return 1; }
    if [ -e "$RG_D_DATA" ] && { [ -L "$RG_D_DATA" ] || [ ! -d "$RG_D_DATA" ]; }; then
      message 'unsafe WebUI runtime directory'; return 1
    fi
    mkdir -p "$RG_D_DATA" && chmod 700 "$RG_D_DATA" || return 1
    [ ! -L "$RG_D_DATA/dnssec.lock" ] || return 1
    exec 7> "$RG_D_DATA/dnssec.lock" || return 1
    if ! flock -n 7; then message 'DNSSEC diagnostics already running'; return 1; fi
    RG_D_STARTED=$(epoch)
    RG_D_ID="${RG_D_STARTED}-$$"
    {
      printf '{"schema":1,"kind":"dnssec","requestId":';quote "$RG_D_ID"
      printf ',"status":"running","startedEpoch":%s,"completedEpoch":0,"message":"Authenticated DoT DNSSEC diagnostics running","checks":[],"resolvers":[]}\n' "$RG_D_STARTED"
    } | atomic || return 1
    RG_INSPECT_CONFIG_HELD=0
    RG_INSPECT_DIR=''
    trap '_CleanupInspectorSession_' EXIT HUP INT TERM
    _RequireProbeDependencies_ >/dev/null 2>&1 || { error_result 'Authenticated DoT probe dependency unavailable'; return 1; }
    rg_attempt=0
    until _AcquireConfigLock_; do
      rg_attempt=$((rg_attempt+1))
      [ "$rg_attempt" -lt 6 ] || { error_result 'Configuration busy; DNSSEC diagnostics deferred'; return 1; }
      sleep 1
    done
    RG_INSPECT_CONFIG_HELD=1
    [ ! -L "$RUNTIME/inspectors" ] || { error_result 'Unsafe inspector directory'; return 1; }
    mkdir -p "$RUNTIME/inspectors" || { error_result 'Cannot prepare inspector directory'; return 1; }
    RG_INSPECT_DIR="$RUNTIME/inspectors/$$"
    [ ! -e "$RG_INSPECT_DIR" ] && [ ! -L "$RG_INSPECT_DIR" ] && mkdir "$RG_INSPECT_DIR" || {
      error_result 'Cannot reserve DNSSEC diagnostic session'; return 1;
    }
    PROVIDERS="$RG_INSPECT_DIR/providers.tsv"
    _PrepareProviders_ || { error_result 'Could not snapshot configured authenticated DoT endpoints'; return 1; }
    if ! _ReleaseConfigLock_; then
      error_result 'Could not release DNSSEC diagnostic admission lock'; return 1
    fi
    RG_INSPECT_CONFIG_HELD=0
    rg_outcomes="$RG_INSPECT_DIR/dnssec-outcomes.tsv"
    : > "$rg_outcomes" || { error_result 'Unable to write DNSSEC outcomes'; return 1; }
    rg_pass=0;rg_fail=0;rg_inconclusive=0;rg_count=0
    while IFS='|' read -r rg_id rg_ip rg_tls rg_port rg_extra; do
      [ -n "$rg_id" ] || continue
      rg_count=$((rg_count+1))
      for rg_test in signed rejected bypass; do
        _EvaluateDNSSECProbe_ "$rg_id" "$rg_test" "$RG_INSPECT_DIR/$rg_test.txt" || {
          error_result 'Invalid DNSSEC diagnostic test'; return 1;
        }
        case "$RG_DNSSEC_RESULT" in
          PASS) rg_pass=$((rg_pass+1)) ;;
          FAIL) rg_fail=$((rg_fail+1)) ;;
          INCONCLUSIVE) rg_inconclusive=$((rg_inconclusive+1)) ;;
          *) error_result 'Invalid DNSSEC diagnostic outcome'; return 1 ;;
        esac
        printf '%s|%s|%s|%s\n' "$rg_id" "$rg_test" "$RG_DNSSEC_RESULT" "$RG_DNSSEC_OBSERVED" >> "$rg_outcomes" || {
          error_result 'Unable to save DNSSEC results'; return 1;
        }
      done
    done < "$PROVIDERS"
    [ "$rg_count" -gt 0 ] || { error_result 'No configured authenticated DoT endpoints'; return 1; }
    rg_done=$(epoch)
    {
      printf '{"schema":1,"kind":"dnssec","requestId":';quote "$RG_D_ID"
      printf ',"status":"complete","startedEpoch":%s,"completedEpoch":%s' "$RG_D_STARTED" "$rg_done"
      printf ',"passed":%s,"failed":%s,"inconclusive":%s,"checks":[' "$rg_pass" "$rg_fail" "$rg_inconclusive"
      rg_sep=''
      while IFS='|' read -r rg_id rg_test rg_result rg_observed; do
        printf '%s{"id":' "$rg_sep";quote "$rg_id"
        printf ',"test":';quote "$rg_test"
        printf ',"result":';quote "$rg_result"
        printf ',"observed":';quote "$rg_observed"
        printf '}'
        rg_sep=,
      done < "$rg_outcomes"
      printf '],"resolvers":['
      rg_sep=''
      while IFS='|' read -r rg_id rg_ip rg_tls rg_port rg_extra; do
        printf '%s{"id":' "$rg_sep";quote "$rg_id"
        printf ',"ip":';quote "$rg_ip"
        printf ',"tls":';quote "$rg_tls"
        printf ',"port":';quote "$rg_port"
        printf '}'
        rg_sep=,
      done < "$PROVIDERS"
      printf ']}\n'
    } | atomic || { error_result 'Unable to publish DNSSEC results'; return 1; }
    return 0
  }
  case "${1:-}" in
    run) run ;;
    status) [ -f "$RG_D_DATA/dnssec.htm" ] && [ ! -L "$RG_D_DATA/dnssec.htm" ] && cat "$RG_D_DATA/dnssec.htm" || {
      message 'No DNSSEC diagnostic result yet'; return 1;
    } ;;
    *) message 'Usage: webui [dnssec-run|dnssec-status]'; return 2 ;;
  esac
)
# RESOLVGUARD WEBUI DNSSEC DIAGNOSTICS END
# RESOLVGUARD WEBUI CONFIG BRIDGE BEGIN
# Native Merlin service-event is invoked by an authenticated start_apply.htm
# POST. Only a small allowlisted ASCII data request is accepted;
# never eval, source, or execute any user-supplied text. All writes delegate to
# the same validation, configuration lock, and rollback functions as the CLI.
_RGWebConfig_() (
  umask 077
  rg_dir="$RUNTIME/webui"
  rg_result="$rg_dir/config-action.htm"
  rg_config="$rg_dir/config.htm"
  # Merlin ASUSWRT shared add-on transport, also used by MerlinAU.
  # Only ResolvGuard_config_request is read; other add-ons' keys are untouched.
  rg_shared="${RG_CUSTOM_SETTINGS_FILE:-/jffs/addons/custom_settings.txt}"
  rg_notice() { printf '%s\n' "ResolvGuard WebUI config: $*" >&2; }
  rg_quote() {
    printf '%s' "$1" | LC_ALL=C awk '
      BEGIN {printf "\""}
      {if(NR>1)printf "\\n";
       for(i=1;i<=length($0);i++) {
         c=substr($0,i,1);
         if(c=="\\") printf "\\\\";
         else if(c=="\"") printf "\\\"";
         else if(c==sprintf("%c",9)) printf "\\t";
         else if(c==sprintf("%c",13)) printf "\\r";
         else if(c=="<") printf "\\u003c";
         else if(c==">") printf "\\u003e";
         else if(c=="&") printf "\\u0026";
         else printf "%s",c;
       }}
      END{printf "\""}'
  }
  rg_ready() {
    [ -d "$RUNTIME" ] && [ ! -L "$RUNTIME" ] || return 1
    [ ! -L "$rg_dir" ] && { [ ! -e "$rg_dir" ] || [ -d "$rg_dir" ]; } || return 1
    mkdir -p "$rg_dir" || return 1
    chmod 700 "$rg_dir" || return 1
  }
  rg_atomic() {
    rg_target="$1"
    [ ! -L "$rg_target" ] && { [ ! -e "$rg_target" ] || [ -f "$rg_target" ]; } || return 1
    rg_tmp="$rg_target.new.$$"
    [ ! -e "$rg_tmp" ] && [ ! -L "$rg_tmp" ] || return 1
    if ! cat > "$rg_tmp" || ! chmod 600 "$rg_tmp" || ! mv -f "$rg_tmp" "$rg_target"; then
      rm -f "$rg_tmp"; return 1
    fi
  }
  rg_snapshot() {
    rg_ready || return 1
    [ -f "$SETTINGS" ] && [ ! -L "$SETTINGS" ] || return 1
    [ -f "$EXTRA_PROVIDERS" ] && [ ! -L "$EXTRA_PROVIDERS" ] || return 1
    # Serialize snapshots, including those triggered by SSH saves and cron.
    [ ! -L "$rg_dir/config-snapshot.lock" ] &&
      { [ ! -e "$rg_dir/config-snapshot.lock" ] || [ -f "$rg_dir/config-snapshot.lock" ]; } || return 1
    exec 7> "$rg_dir/config-snapshot.lock" && flock -x 7 || return 1
    # The result feed exists even before the first save. No flash write.
    if [ ! -e "$rg_result" ] && [ ! -L "$rg_result" ]; then
      rg_publish_result '' idle 'No configuration action completed yet' || :
    fi
    rg_previous=0
    if [ -f "$rg_config" ] && [ ! -L "$rg_config" ]; then
      rg_previous=$(sed -n 's/^.*"revision":\([0-9][0-9]*\),.*$/\1/p' "$rg_config" | head -n 1)
    fi
    case "$rg_previous" in ''|*[!0-9]*) rg_previous=0 ;; esac
    [ "${#rg_previous}" -le 9 ] || rg_previous=0
    rg_revision=$((rg_previous+1))
    rg_epoch=$(date +%s 2>/dev/null || printf 0)
    (
      printf '{"schema":1,"kind":"configuration","revision":%s,"generatedEpoch":%s,"settings":{' \
        "$rg_revision" "$rg_epoch"
      rg_sep=''
      for rg_key in SCHEDULE_INTERVAL_MINUTES FAST_CONFIRM_SECONDS FAIL_THRESHOLD RECOVERY_THRESHOLD TIMEOUT_SECONDS BOOT_MIN_UPTIME_SECONDS SYSLOG_HEALTH_INTERVAL_MINUTES; do
        rg_value=$(sed -n "s/^${rg_key}=//p" "$SETTINGS" | head -n 1)
        case "$rg_value" in ''|*[!0-9]*) rg_value=0 ;; esac
        rg_value=$(printf '%s\n' "$rg_value" | awk '{printf "%.0f",$1+0}')
        printf '%s' "$rg_sep"; rg_quote "$rg_key"; printf ':'; printf '%s' "$rg_value"
        rg_sep=,
      done
      rg_recursive=false
      if _RecursiveUnboundProduction_; then rg_recursive=true; fi
      rg_auto=false;rg_hold=false
      if [ "$rg_recursive" = false ] && [ -f "$SCHEDULE_MARKER" ] && [ ! -L "$SCHEDULE_MARKER" ] &&
         [ -f "$AUTO_FAILOVER_MARKER" ] && [ ! -L "$AUTO_FAILOVER_MARKER" ]; then
        if _CheckAutomaticFailoverAuthorization_ >/dev/null 2>&1; then
          rg_auto=true
        else
          rg_hold=true
        fi
      fi
      # Review data is a read-only representation of the same v5 policy
      # fingerprint accepted by the CLI. The approval operation rechecks it
      # under WAN/config locks; these fields never grant permission themselves.
      rg_approval="$(_GetPolicyApprovalState_ 2>/dev/null || :)"
      rg_approval_code="${rg_approval%% *}"
      case "$rg_approval_code" in VALID|MISSING|CHANGED|INVALID|BLOCKED) :;; *) rg_approval_code=BLOCKED;; esac
      rg_fingerprint="$(_GetPolicyFingerprint_ 2>/dev/null || :)"
      case "$rg_fingerprint" in ''|*[!0-9a-f]*) rg_fingerprint='';; esac
      [ "${#rg_fingerprint}" -eq 64 ] || rg_fingerprint=''
      rg_pool="$(_GetActiveWANPool_ 2>/dev/null || :)"
      rg_reviewable=false
      if [ "$rg_recursive" = false ] && [ "$rg_pool" = preferred ] &&
         [ -n "$rg_fingerprint" ] && [ ! -e "$PENDING_TRANSACTION" ] &&
         [ ! -e "$RECOVERY_HOLD" ]; then rg_reviewable=true; fi
      printf '},"policy":{"approval":'; rg_quote "$rg_approval_code"
      printf ',"message":'; rg_quote "$rg_approval"
      printf ',"fingerprint":'; rg_quote "$rg_fingerprint"
      printf ',"preferredRulelist":'; rg_quote "$(cat "$PREF_RULELIST" 2>/dev/null || :)"
      printf ',"stubbyConfig":'; rg_quote "$WAN_STUBBY_CONFIG"
      printf ',"caFile":'; rg_quote "$CA_FILE"
      printf ',"reviewable":%s,"recursiveUnbound":%s,"automaticMarker":%s,' \
        "$rg_reviewable" "$rg_recursive" \
        "$( [ -f "$AUTO_FAILOVER_MARKER" ] && [ ! -L "$AUTO_FAILOVER_MARKER" ] && printf true || printf false )"
      printf '"preferred":['
      rg_sep=''
      if [ -s "$PREF_PROVIDERS" ] && [ ! -L "$PREF_PROVIDERS" ]; then
        while IFS='|' read -r rg_pid rg_pip rg_ptls rg_pinternal rg_pport rg_extra; do
          case "$rg_pid" in wan[0-9]*) :;; *) continue;; esac
          [ -z "$rg_extra" ] || continue
          printf '%s{"id":' "$rg_sep"; rg_quote "$rg_pid"
          printf ',"ip":';rg_quote "$rg_pip"
          printf ',"tls":';rg_quote "$rg_ptls"
          printf ',"port":';rg_quote "$rg_pport"
          printf '}'
          rg_sep=,
        done < "$PREF_PROVIDERS"
      fi
      printf '],"checks":['
      rg_sep=''
      if [ -f "$CHECKS" ] && [ ! -L "$CHECKS" ]; then
        while IFS='|' read -r rg_hostname rg_type rg_rcode rg_count rg_expected rg_extra; do
          case "$rg_hostname" in ''|\#*) continue;; esac
          [ -z "$rg_extra" ] || continue
          printf '%s{"name":' "$rg_sep";rg_quote "$rg_hostname"
          printf ',"type":';rg_quote "$rg_type"
          printf ',"rcode":';rg_quote "$rg_rcode"
          printf ',"minAnswers":';rg_quote "$rg_count"
          printf ',"expected":';rg_quote "$rg_expected"
          printf '}'
          rg_sep=,
        done < "$CHECKS"
      fi
      printf ']},"monitoringEnabled":%s,"autoFailoverEnabled":%s,"requiresPolicyReview":%s,"policySafetyHold":%s,' \
        "$( [ -f "$SCHEDULE_MARKER" ] && [ ! -L "$SCHEDULE_MARKER" ] && printf true || printf false )" \
        "$rg_auto" "$rg_hold" "$rg_hold"
      printf '"backups":['
      rg_sep=''
      while IFS='|' read -r rg_id rg_ip rg_tls rg_port rg_extra; do
        case "$rg_id" in ''|'#'*) continue ;; esac
        [ -z "$rg_extra" ] && _IsValidID_ "$rg_id" && _IsValidIP_ "$rg_ip" && \
          _IsValidDomain_ "$rg_tls" && _IsValidTLSPort_ "$rg_port" || continue
        case "$rg_id" in wan[0-9]*) continue ;; esac
        printf '%s{"id":' "$rg_sep"; rg_quote "$rg_id"
        printf ',"ip":'; rg_quote "$rg_ip"
        printf ',"tls":'; rg_quote "$rg_tls"
        printf ',"port":%s}' "$rg_port"
        rg_sep=,
      done < "$EXTRA_PROVIDERS"
      printf '],"script":{"version":';rg_quote "$SCRIPT_VERSION"
      printf ',"build":';rg_quote "$SCRIPT_VERSTAG"
      printf ',"channel":';rg_quote "$UPDATE_CHANNEL";printf '}}\n'
    ) | rg_atomic "$rg_config"
  }
  rg_publish_result() {
    rg_id="$1"; rg_status="$2"; rg_message="$3"
    rg_ready || return 1
    (
      printf '{"schema":1,"requestId":';rg_quote "$rg_id"
      printf ',"status":';rg_quote "$rg_status"
      printf ',"message":';rg_quote "$rg_message"
      case "${rg_op:-}" in script-check|script-install)
        printf ',"latestVersion":';rg_quote "${rg_latest_version:-}"
        printf ',"latestBuild":';rg_quote "${rg_latest_build:-}"
        printf ',"channel":';rg_quote "$UPDATE_CHANNEL" ;;
      esac
      printf ',"completedEpoch":%s}\n' "$(date +%s 2>/dev/null || printf 0)"
    ) | rg_atomic "$rg_result"
  }
  rg_apply() {
    rg_notice 'received firmware configuration event'
    if [ "$ROOT" != "$INSTALL_ROOT" ] || ! _IsInstallationComplete_; then
      rg_notice 'installed script or installation marker unavailable'
      return 1
    fi
    # Firmware delivers a fixed action name. The independent bounded payload
    # is persisted by start_apply.htm under this one namespaced custom key.
    rg_ready || return 1
    [ ! -L "$rg_dir/config-request.lock" ] &&
      { [ ! -e "$rg_dir/config-request.lock" ] || [ -f "$rg_dir/config-request.lock" ]; } || return 1
    exec 6> "$rg_dir/config-request.lock" && flock -x 6 || return 1
    [ -f "$rg_shared" ] && [ ! -L "$rg_shared" ] || {
      rg_notice 'shared firmware settings file not available'; return 1;
    }
    rg_token=$(LC_ALL=C awk '
      $1=="ResolvGuard_config_request" { n++; if (NF==2) v=$2; else bad=1 }
      END { if(n==1 && !bad) print v; else exit 1 }
    ' "$rg_shared") || { rg_notice 'missing or ambiguous namespaced request';return 1; }
    # MerlinAU-style custom-settings transport carries the request through
    # amng_custom JSON. The payload is bounded and allowlisted below; it has
    # no reason to require a base64 applet or extra Entware dependency.
    # Preserve raw separators; the shell never evaluates payload contents.
    [ "${#rg_token}" -le 960 ] || { rg_notice 'oversized config request'; return 1; }
    rg_payload="$rg_token"
    # ASCII-only data. No control characters, shell syntax, whitespace, or
    # line breaks may cross the firmware service event boundary.
    case "$rg_payload" in ''|*[!A-Za-z0-9_.:/@+?%=\|\-]*) rg_notice 'invalid data characters';return 1 ;; esac
    IFS='|' read -r rg_id rg_op rg_a rg_b rg_c rg_d rg_e rg_f rg_overflow <<EOF_RG_WEB_CONFIG
$rg_payload
EOF_RG_WEB_CONFIG
    case "$rg_id" in ''|*[!0-9]*) return 1 ;; esac
    [ "${#rg_id}" -ge 11 ] && [ "${#rg_id}" -le 18 ] && [ -z "$rg_overflow" ] || return 1
    # The shared key persists until another form save replaces it. Prevent
    # duplicate event delivery from reapplying an already processed request.
    rg_seen="$rg_dir/config-last-request"
    [ ! -L "$rg_seen" ] && { [ ! -e "$rg_seen" ] || [ -f "$rg_seen" ]; } || return 1
    if [ -f "$rg_seen" ] && [ "$(cat "$rg_seen")" = "$rg_id" ]; then
      rg_notice 'duplicate configuration event ignored'
      return 1
    fi
    rg_result_status=error;rg_message='Configuration rejected; see router log'
    # Older actions use at most four arguments; reject surplus fields.
    # Health-check edits use six fields with the existing transactional editor.
    case "$rg_op" in
      check-add|check-edit|check-delete) : ;;
      *) [ "${#rg_token}" -le 560 ] && [ -z "$rg_e" ] && [ -z "$rg_f" ] || {
           rg_notice 'oversized or extra request arguments'; return 1; } ;;
    esac
    case "$rg_op" in
      setting)
        if [ -z "$rg_c" ] && [ -z "$rg_d" ]; then
        case "$rg_a" in
          SCHEDULE_INTERVAL_MINUTES|FAST_CONFIRM_SECONDS|FAIL_THRESHOLD|RECOVERY_THRESHOLD|TIMEOUT_SECONDS|BOOT_MIN_UPTIME_SECONDS|SYSLOG_HEALTH_INTERVAL_MINUTES)
            if _SetSetting_ "$rg_a" "$rg_b"; then rg_result_status=success;rg_message='Monitoring setting saved'; fi ;;
        esac
        fi ;;
      monitor-on|monitor-off)
        rg_message='Monitoring state changed or scheduling safeguards rejected the request'
        if [ -z "$rg_a" ] && [ -z "$rg_b" ] && [ -z "$rg_c" ] && [ -z "$rg_d" ]; then
          if [ "$rg_op" = monitor-on ] && [ ! -e "$SCHEDULE_MARKER" ] &&
             _EnableScheduledMonitoring_ confirmed quiet; then
            rg_result_status=success;rg_message='Recurring DNS monitoring enabled'
          elif [ "$rg_op" = monitor-off ] && [ -f "$SCHEDULE_MARKER" ] &&
               _DisableScheduledMonitoring_ quiet; then
            rg_result_status=success;rg_message='Monitoring and automatic failover disabled'
          fi
        fi ;;
      auto-on|auto-off)
        rg_message='Failover state changed or authorization/safety checks rejected the request'
        if [ -z "$rg_a" ] && [ -z "$rg_b" ] && [ -z "$rg_c" ] && [ -z "$rg_d" ]; then
          if [ "$rg_op" = auto-on ] && [ ! -e "$AUTO_FAILOVER_MARKER" ]; then
            # Preserve only a bounded, known safety diagnostic in the JSON
            # response. The underlying command may print other internal data;
            # never echo that complete output to the browser.
            if rg_auto_output="$(_EnableAutomaticFailover_ web 2>&1)"; then
              rg_result_status=success
              rg_message='Automatic DNS failover enabled after policy and path verification'
            else
              rg_auto_reason="$(printf '%s\n' "$rg_auto_output" | LC_ALL=C awk '
                /^LAN DNS NOT READY:/ && lan=="" {lan=$0}
                /^INFRASTRUCTURE NOT READY:/ && infra=="" {infra=$0}
                /^ERROR: / && error=="" {error=substr($0,8)}
                END {
                  if (lan!="") chosen=lan
                  else if (infra!="") chosen=infra
                  else chosen=error
                  gsub(/[^ -~]/,"",chosen)
                  if (length(chosen)>180) chosen=substr(chosen,1,180)
                  print chosen
                }
              ')"
              if [ -n "$rg_auto_reason" ]; then
                rg_message="$rg_auto_reason"
              fi
              rg_notice "automatic failover blocked: $rg_message"
            fi
          elif [ "$rg_op" = auto-off ] && [ -f "$AUTO_FAILOVER_MARKER" ] &&
               _DisableAutomaticFailover_ web; then
            rg_result_status=success;rg_message='Automatic DNS failover disabled; monitoring remains enabled'
          fi
        fi ;;
      check-add)
        rg_message='DNS health-check rule rejected; check the fields or inspect the router log'
        if [ -z "$rg_f" ] && _IsValidDNSCheck_ "$rg_a" "$rg_b" "$rg_c" "$rg_d" "$rg_e" &&
           _ChangeTSVFile_ "$CHECKS" check add "$rg_a|$rg_b" "$rg_a|$rg_b|$rg_c|$rg_d|$rg_e"; then
          rg_result_status=success;rg_message='DNS health check added; policy reapproval may be required'
        fi ;;
      check-edit)
        rg_message='DNS health-check edit rejected; check current key and fields'
        # Hostname/type identify the immutable check key during an edit.
        # To change that identity, remove the rule then add a new one.
        rg_old_host="${rg_a%/*}";rg_old_type="${rg_a##*/}"
        if [ "$rg_old_host" != "$rg_a" ] && [ "$rg_old_host" = "$rg_b" ] &&
           _IsValidRecordType_ "$rg_old_type" &&
           { [ "$rg_old_type" = "$rg_c" ] || ! _IsSupportedHealthRecordType_ "$rg_old_type"; } &&
           _IsValidDNSCheck_ "$rg_b" "$rg_c" "$rg_d" "$rg_e" "$rg_f" &&
           _ChangeTSVFile_ "$CHECKS" check edit "$rg_old_host|$rg_old_type" "$rg_b|$rg_c|$rg_d|$rg_e|$rg_f"; then
          rg_result_status=success;rg_message='DNS health check updated; policy reapproval may be required'
        fi ;;
      check-delete)
        rg_message='DNS health-check deletion rejected (cannot remove the last valid rule)'
        if [ -z "$rg_c" ] && [ -z "$rg_d" ] && [ -z "$rg_e" ] && [ -z "$rg_f" ] &&
           _IsValidDomain_ "$rg_a" && _IsValidRecordType_ "$rg_b" &&
           _ChangeTSVFile_ "$CHECKS" check del "$rg_a|$rg_b"; then
          rg_result_status=success;rg_message='DNS health check removed; policy reapproval may be required'
        fi ;;
      backup-add|backup-edit)
        if [ -n "$rg_a" ] && [ "${#rg_a}" -le 32 ] && [ "${#rg_b}" -le 48 ] && [ "${#rg_c}" -le 253 ] &&
           _IsValidID_ "$rg_a" && _IsValidIP_ "$rg_b" && _IsValidDomain_ "$rg_c" && _IsValidTLSPort_ "$rg_d"; then
          case "$rg_a" in wan[0-9]*) :;; *)
            if [ "$rg_op" = backup-add ]; then rg_kind=add; else rg_kind=edit; fi
            if _ChangeTSVFile_ "$EXTRA_PROVIDERS" provider "$rg_kind" "$rg_a" "$rg_a|$rg_b|$rg_c|$rg_d"; then
              rg_result_status=success;rg_message='Backup resolver saved; review DNS policy before automatic failover'
            fi;; esac
        fi ;;
      backup-delete)
        if [ -z "$rg_b" ] && [ -z "$rg_c" ] && [ -z "$rg_d" ] && _IsValidID_ "$rg_a"; then
          case "$rg_a" in wan[0-9]*) :;; *)
            if _ChangeTSVFile_ "$EXTRA_PROVIDERS" provider del "$rg_a"; then
              rg_result_status=success;rg_message='Backup resolver removed; review DNS policy before automatic failover'
            fi ;; esac
        fi ;;
      preset)
        if [ -z "$rg_b" ] && [ -z "$rg_c" ] && [ -z "$rg_d" ]; then
          case "$rg_a" in GO|CS|QS)
            if _InstallBackupPreset_ "$rg_a"; then rg_result_status=success;rg_message='Backup resolver pair saved; policy review required'; fi ;;
          esac
        fi ;;
      policy-approve)
        rg_message='Policy approval blocked. Review the current policy and check /tmp/resolvguard-webui-config.log.'
        if [ -z "$rg_b" ] && [ -z "$rg_c" ] && [ -z "$rg_d" ] &&
           [ "${#rg_a}" -eq 64 ]; then
          case "$rg_a" in ''|*[!0-9a-f]*) :;; *)
            if _ApprovePolicy_ 'Approve reviewed WAN DNS policy?' web "$rg_a"; then
              rg_result_status=success
              if [ -f "$AUTO_FAILOVER_MARKER" ] && [ ! -L "$AUTO_FAILOVER_MARKER" ]; then
                rg_message='Reviewed policy approved; existing failover authorization marker may resume switching'
              else
                rg_message='Reviewed policy approved; automatic failover remains disabled until enabled separately'
              fi
            fi;; esac
        fi ;;
      script-check|script-install)
        rg_message='Unable to check the selected update channel'
        if [ -z "$rg_c" ] && [ -z "$rg_d" ] &&
           { [ "$rg_op" = script-check ] || _IsValidVersion_ "$rg_a"; } &&
           _ReadReleaseManifest_; then
          rg_latest_version="$RELEASE_VERSION"
          rg_latest_build="$RELEASE_VERSTAG"
          rg_newer=0
          if _IsNewerVersion_ "$RELEASE_VERSION" "$SCRIPT_VERSION" ||
             { [ "$UPDATE_CHANNEL" = development ] &&
               [ "$RELEASE_VERSION" = "$SCRIPT_VERSION" ] &&
               _IsNewerBuildTag_ "$RELEASE_VERSTAG" "$SCRIPT_VERSTAG"; }; then
            rg_newer=1
          fi
          if [ "$rg_op" = script-check ]; then
            if [ "$rg_newer" = 1 ]; then
              rg_result_status=available;rg_message='A script update is available'
            else
              rg_result_status=current;rg_message='ResolvGuard is up to date'
            fi
          elif [ "$rg_newer" != 1 ]; then
            rg_message='No newer script version is available. Check again.'
          elif [ "$rg_a" != "$RELEASE_VERSION" ] || [ "$rg_b" != "$RELEASE_VERSTAG" ]; then
            rg_message='Available version changed. Check again before installing.'
          elif _ApplyVerifiedUpdate_; then
            rg_result_status=updated;rg_message='Script update installed and verified'
          else
            rg_message='Script update failed or was blocked. Inspect SSH status before retrying.'
          fi
        fi ;;
    esac
    if [ "$rg_result_status" = success ]; then
      # Run the snapshot in a child so its flock descriptor is closed before
      # the immediate status publisher takes its own configuration snapshot.
      (rg_snapshot) || rg_notice 'saved but snapshot publishing failed'
      # A configuration save can invalidate policy authorization immediately.
      # Refresh read-only live status now, not only after the next cron cycle.
      _RGWebUI_ publish >/dev/null 2>&1 || rg_notice 'saved; live status refresh deferred to next scheduled check'
    fi
    rg_publish_result "$rg_id" "$rg_result_status" "$rg_message" || return 1
    printf '%s\n' "$rg_id" | rg_atomic "$rg_seen" || return 1
    case "$rg_result_status" in success|available|current|updated) return 0 ;; *) return 1 ;; esac
  }
  case "${1:-}" in
    snapshot) rg_snapshot ;;
    apply) rg_apply ;;
    *) return 1 ;;
  esac
)
# RESOLVGUARD WEBUI CONFIG BRIDGE END

# RESOLVGUARD WEBUI INLINE BEGIN (monitoring snapshots and authenticated configuration)
# All controller functions and variables execute in a subshell to avoid
# altering the DNS monitor's globals, options, locks, and exit traps.
_RGWebUI_() (
  umask 077
  RG_ROOT=${RG_WEBUI_ROOT:-$ROOT}
  RG_RUNTIME=${RG_WEBUI_RUNTIME:-$RUNTIME}
  RG_WEB=${RG_WEBUI_WWW:-/www/user}
  RG_MENU=${RG_WEBUI_MENU:-/www/require/modules/menuTree.js}
  RG_MENU_TMP=${RG_WEBUI_MENU_TMP:-/tmp/menuTree.js}
  RG_LOCK=${RG_WEBUI_LOCK:-/tmp/addonwebui.lock}
  RG_DATA="$RG_RUNTIME/webui"
  RG_ASSETS="$RG_ROOT"
  RG_TITLE=ResolvGuard
  RG_MARKER='ResolvGuard WebUI Integration v1'

  say() { printf '%s\n' "$*"; }
  err() { printf 'ResolvGuard WebUI: %s\n' "$*" >&2; }
  # HTML/JSON receives no private WAN credentials; never publish config/settings.conf.
  # Print JSON-quoted string with minimal, portable escaping.
  jsonq() {
    printf '%s' "$1" | LC_ALL=C awk '
    BEGIN { printf "\"" }
    {
      if (NR>1) printf "\\n"
      for (i=1;i<=length($0);i++) {
        c=substr($0,i,1)
        if (c=="\\") printf "\\\\"
        else if (c=="\"") printf "\\\""
        else if (c==sprintf("%c",9)) printf "\\t"
        else if (c==sprintf("%c",13)) printf "\\r"
        else if (c=="<") printf "\\u003c"
        else if (c==">") printf "\\u003e"
        else if (c=="&") printf "\\u0026"
        else printf "%s", c
      }
    }
    END { printf "\"" }
    '
  }
  number() { case "$1" in ''|*[!0-9]*) printf '0';; *) printf '%s' "$1";; esac; }
  safe_pool() { case "$1" in preferred|filtered1|filtered2|backup[0-9]*|wanpool[0-9]*) printf '%s' "$1" ;; *) printf unknown ;; esac; }
  mode_name() {
    if [ ! -f "$SCHEDULE_MARKER" ] || [ -L "$SCHEDULE_MARKER" ]; then printf inactive
    elif [ ! -f "$AUTO_FAILOVER_MARKER" ] || [ -L "$AUTO_FAILOVER_MARKER" ]; then printf monitoring
    elif _RecursiveUnboundProduction_; then printf monitoring
    # Use the same live, fingerprint-aware authorization check as the SSH
    # menu. An approval file existing does not mean its policy is still valid.
    elif _CheckAutomaticFailoverAuthorization_ >/dev/null 2>&1; then printf automatic
    else printf hold; fi
  }
  # Dashboard only: inspect the active main configuration and explicit
  # servers-file sources. General config includes (including blocklists) are
  # outside this inventory. Never use this view to authorize WAN writes.
  dnsmasq_path_file() {
    local file depth kind bytes lines line value domain destination address port
    file=$1;depth=$2;kind=$3
    case "$file" in /*) : ;; *) return 1 ;; esac
    case "$file" in *..*|*[!A-Za-z0-9_./-]*) return 1 ;; esac
    [ "$depth" -le 8 ] && [ -f "$file" ] && [ ! -L "$file" ] && [ -r "$file" ] || return 1
    case "|$RG_PATH_SEEN|" in *"|$file|"*) return 1 ;; esac
    RG_PATH_SEEN="$RG_PATH_SEEN|$file"
    RG_PATH_FILES=$((RG_PATH_FILES + 1))
    bytes=$(wc -c < "$file") || return 1
    RG_PATH_BYTES=$((RG_PATH_BYTES + bytes))
    [ "$RG_PATH_FILES" -le 32 ] && [ "$RG_PATH_BYTES" -le 67108864 ] || return 1

    # Filter large ad-block lists in one pass. A #port or /# is not a comment.
    lines=$(LC_ALL=C awk -v kind="$kind" '
      /^[[:space:]]*#/ || /^[[:space:]]*$/ {next}
      {
        sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+#.*$/, ""); sub(/[[:space:]]+$/, "")
        sub(/[[:space:]]*=[[:space:]]*/, "=")
        # Named local-only zones do not forward queries. Skip them before
        # the routing record limit (Diversion can supply thousands of them).
        # Keep ambiguous scopes and unsupported servers-file syntax for validation.
        if ($0 ~ /^(local|server)=\/[A-Za-z0-9-]+([.][A-Za-z0-9-]+)*[.]?\/$/ &&
            (kind == "config" || $0 ~ /^server=/)) next
        if ($0 ~ /^(server|local|rev-server|servers-file|resolv-file|conf-file|conf-dir|conf-script|port|no-resolv|enable-dbus|enable-ubus)(=|$)/) {
          if (++count > 4096) exit 1
          print
        }
      }
    ' "$file") || return 1
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      RG_PATH_LINES=$((RG_PATH_LINES + 1))
      [ "$RG_PATH_LINES" -le 4096 ] || return 1
      case "$kind:$line" in
        servers:server=*|servers:rev-server=*) : ;;
        servers:*) return 1 ;; # servers-file is not a general config include
      esac
      case "$line" in
        no-resolv) RG_PATH_NO_RESOLV=1 ;;
        port=*)
          port=${line#*=}
          case "$port" in ''|*[!0-9]*) return 1 ;; esac
          [ "$port" -le 65535 ] || return 1
          if [ "$port" -eq 0 ]; then RG_PATH_DISABLED=1; fi
          ;;
        conf-file=*|conf-dir=*|conf-script=*) RG_PATH_LIMITED=1 ;;
        servers-file=*) dnsmasq_path_file "${line#*=}" "$((depth + 1))" servers || return 1 ;;
        server=/*|local=/*)
          value=${line#*=/}
          domain=${value%%/*};destination=${value#*/}
          # Accept simple named scopes. Root, wildcard, unqualified-name,
          # multi-domain and other ambiguous forms remain unverified.
          [ "$value" != "$destination" ] || return 1
          domain=${domain%.}
          _IsValidDomain_ "$domain" || return 1
          case "$destination" in
            '') continue ;; # local-only zone, not a forwarding destination
            '#') RG_PATH_STANDARD=$((RG_PATH_STANDARD + 1)); continue ;;
          esac
          case "$destination" in */*|*@*) return 1 ;; esac
          address=${destination%%#*}
          if [ "$address" != "$destination" ]; then
            port=${destination#*#}
            case "$port" in ''|*[!0-9]*) return 1 ;; esac
            [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || return 1
          fi
          _IsValidIP_ "$address" || return 1
          printf 'rule|%s|%s|%s\n' "$domain" "$destination" "$file"
          ;;
        server=*)
          RG_PATH_DEFAULTS=$((RG_PATH_DEFAULTS + 1))
          case "$line" in
            server=127.0.0.1#53535) RG_PATH_DEFAULT=unbound ;;
            server=127.0.1.1|server=127.0.1.1#53) RG_PATH_DEFAULT=stubby ;;
            *) RG_PATH_DEFAULT=unknown ;;
          esac
          ;;
        # Do not claim exclusive routing for sources we do not interpret.
        *) return 1 ;;
      esac
    done <<EOF_RG_DNSMASQ_PATH
$lines
EOF_RG_DNSMASQ_PATH
    return 0
  }
  dnsmasq_paths() (
    RG_PATH_SEEN='';RG_PATH_FILES=0;RG_PATH_BYTES=0;RG_PATH_LINES=0
    RG_PATH_NO_RESOLV=0;RG_PATH_DISABLED=0;RG_PATH_DEFAULTS=0
    RG_PATH_DEFAULT=unknown;RG_PATH_STANDARD=0;RG_PATH_LIMITED=0
    dnsmasq_path_file "$1" 0 config || exit 1
    if [ "$RG_PATH_NO_RESOLV" -ne 1 ] || [ "$RG_PATH_DISABLED" -ne 0 ] ||
       [ "$RG_PATH_DEFAULTS" -ne 1 ]; then
      RG_PATH_DEFAULT=unknown
    fi
    printf 'summary|%s|%s|%s\n' "$RG_PATH_DEFAULT" "$RG_PATH_STANDARD" "$RG_PATH_LIMITED"
  )


  # Import only the completed cron cycle. No probing and no read of current pending
  # cycle; caller invokes this after SCHEDULE UTC END was written.
  extract_cycle() {
    [ -f "$RG_RUNTIME/scheduled.log" ] && [ ! -L "$RG_RUNTIME/scheduled.log" ] || return 1
    LC_ALL=C awk '
     /^SCHEDULE UTC: / {buf=""; start=$3; active=0; next}
     /^SCHEDULE UTC END: / { if ($0 ~ /result=/) {last=buf; last_start=start; last_end=$4; last_rc=$5; last_router=$6} next }
     { if (start!="") buf=buf $0 "\n" }
     END { if(last_start!="") {print "CYCLE|"last_start"|"last_end"|"last_rc"|"last_router; printf "%s",last} }
    ' "$RG_RUNTIME/scheduled.log"
  }

  publish() {
    [ -d "$RG_RUNTIME" ] && [ ! -L "$RG_RUNTIME" ] || { err 'runtime unavailable or unsafe'; return 1; }
    if [ -e "$RG_DATA" ] && { [ -L "$RG_DATA" ] || [ ! -d "$RG_DATA" ]; }; then
      err 'refusing unsafe webui runtime directory'; return 1
    fi
    mkdir -p "$RG_DATA" || return 1
    chmod 700 "$RG_DATA" || :
    # On-demand history files are public only to the authenticated Merlin WebUI.
    # Reject unsafe replacements before exposing them through /ext/ResolvGuard.
    for history_file in history.tsv history-failures.tsv; do
      if [ -L "$RG_DATA/$history_file" ] ||
         { [ -e "$RG_DATA/$history_file" ] && [ ! -f "$RG_DATA/$history_file" ]; }; then
        err 'unsafe history detail file'; return 1
      fi
      [ -f "$RG_DATA/$history_file" ] || : > "$RG_DATA/$history_file" || return 1
      chmod 600 "$RG_DATA/$history_file" || return 1
    done
    exec 8> "$RG_DATA/publish.lock" || return 1
    flock -x 8 || return 1
    # Only one publisher can hold this lock. Previous active-members-PID
    # scratch files are no longer in use, so clear them before the new cycle.
    # Never remove symlinks, directories or names without a numeric PID.
    for stale_member in "$RG_DATA"/active-members-*; do
      [ -f "$stale_member" ] && [ ! -L "$stale_member" ] || continue
      stale_pid=${stale_member##*/active-members-}
      case "$stale_pid" in ''|*[!0-9]*) continue ;; esac
      rm -f "$stale_member" || { err 'unable to remove stale active-members scratch file'; return 1; }
    done
    cycle="$RG_DATA/cycle-$$"
    observations="$RG_DATA/observations-$$"
    trap 'rm -f "$cycle" "$observations" "$RG_DATA"/active-members-"$$" "$RG_DATA"/status-"$$".tmp "$RG_DATA"/history-"$$".tmp "$RG_DATA"/events-"$$".tmp "$RG_DATA"/history-failures-"$$".tmp "$RG_DATA"/trim-count.new."$$" "$RG_DATA"/last-end.new."$$"' EXIT HUP INT TERM
    extract_cycle > "$cycle" || :
    # First publish can precede the first cron cycle. Do not invent green state.
    header=$(sed -n '1p' "$cycle")
    case "$header" in CYCLE\|*) ;; *) header='CYCLE|||result=unknown' ;; esac
    start=$(printf '%s\n' "$header" | cut -d'|' -f2)
    done_at=$(printf '%s\n' "$header" | cut -d'|' -f3)
    result=$(printf '%s\n' "$header" | cut -d'|' -f4 | sed 's/^result=//')
    # Router wall clock captured with the completed cycle. It is for display
    # only; retained monitoring/history timestamps stay unambiguously UTC.
    router_end=$(printf '%s\n' "$header" | cut -d'|' -f5 | sed 's/^routerTime=//')
    case "$router_end" in
      ????-??-??T??:??:??[+-]????) : ;;
      *) router_end='' ;;
    esac
    # Per-resolver state: consider failure on any monitored policy check within
    # the latest complete cycle. Last-pass-only summaries could mask failures.
    awk '
      NR==1 {next}
      {
        line=$0; sub(/^[[:space:]]+/, "", line)
        n=split(line,p,/[[:space:]]+/)
        if(n<3)next
        if (p[1]!="PASS" && p[1]!="FAIL")next
        if(p[2]!~/^[a-zA-Z][a-zA-Z0-9_-]*$/)next
        id=p[2]; if(!(id in seen)){seen[id]=1;ids[++k]=id}
        if(p[1]=="FAIL") fail[id]++
        else pass[id]++
      }
      END {for(i=1;i<=k;i++){id=ids[i];state=fail[id]?"fail":(pass[id]?"ok":"unknown");print id"|"state"|"pass[id]+0"|"fail[id]+0}}
    ' "$cycle" > "$observations"
    # Use the saved enrolled preferred identities; no invented provider names.
    providers="$RG_ROOT/state/preferred-providers.tsv"
    current_pool=preferred
    if [ -f "$RG_ROOT/state/active-pool" ] && [ ! -L "$RG_ROOT/state/active-pool" ]; then
      current_pool=$(sed -n '1p' "$RG_ROOT/state/active-pool")
    fi
    current_pool=$(safe_pool "$current_pool")
    mode=$(mode_name)
    interval=1
    if [ -f "$RG_ROOT/config/settings.conf" ] && [ ! -L "$RG_ROOT/config/settings.conf" ]; then
      setting=$(grep '^SCHEDULE_INTERVAL_MINUTES=' "$RG_ROOT/config/settings.conf" | tail -n 1 | cut -d= -f2 | tr -dc '0-9')
      case "$setting" in 1|2|5|10|15|20|30|60) interval=$setting;; esac
    fi
    epoch=$(date -u +%s 2>/dev/null || printf 0)
    # Make one append per completed cycle by remembering its exact END timestamp.
    old_end=''
    [ -f "$RG_DATA/last-end" ] && old_end=$(cat "$RG_DATA/last-end")
    if [ -n "$done_at" ] && [ "$done_at" != "$old_end" ]; then
      [ ! -L "$RG_DATA/history.tsv" ] || { err 'unsafe history'; return 1; }
      # Keep actual endpoint identity alongside each completed observation.
      # The captured cycle metadata was emitted under the monitor config lock,
      # not reconstructed from today's potentially renumbered wanN roster.
      awk -F'|' -v finished="$done_at" -v router="$router_end" '
        FILENAME==ARGV[1] {
          if ($1=="WEBUI RESOLVER IDENTITY" && $2 ~ /^wan[0-9]+$/ &&
              $3 ~ /^[0-9a-fA-F:.]+$/ && $4 ~ /^[A-Za-z0-9_.-]+$/ &&
              $5 ~ /^[0-9]+$/ && !known[$2]++) {
            ids[++n]=$2; ip[$2]=$3; tls[$2]=$4; port[$2]=$5
          }
          next
        }
        $1 ~ /^wan[0-9]+$/ && $2 ~ /^(ok|fail|unknown)$/ {state[$1]=$2}
        END {
          for(i=1;i<=n;i++) {
            id=ids[i]; result=(id in state)?state[id]:"unknown"
            print finished"|"id"|"result"|"router"|"ip[id]"|"tls[id]"|"port[id]
          }
        }
      ' "$cycle" "$observations" >> "$RG_DATA/history.tsv" || return 1
      # Preserve the newest 40,320 rows; trim only every 60 completed cycles
      # instead of rewriting the entire file every minute.
      old_trim_count=0
      [ -f "$RG_DATA/trim-count" ] && old_trim_count=$(cat "$RG_DATA/trim-count")
      case "$old_trim_count" in ''|*[!0-9]*) old_trim_count=0 ;; esac
      old_trim_count=$((old_trim_count+1))
      if [ "$old_trim_count" -ge 60 ]; then
        old_trim_count=0
        if [ -f "$RG_DATA/history.tsv" ]; then
          tail -n 40320 "$RG_DATA/history.tsv" > "$RG_DATA/history-$$.tmp" &&
            mv "$RG_DATA/history-$$.tmp" "$RG_DATA/history.tsv"
        fi
      fi
      printf '%s\n' "$old_trim_count" > "$RG_DATA/trim-count.new.$$" &&
        mv "$RG_DATA/trim-count.new.$$" "$RG_DATA/trim-count"
      if [ ! -L "$RG_DATA/events.tsv" ]; then
        grep -E '^(DNS FAILOVER:|DNS FAILBACK:|DNS FILTERED|DNS RESOLVER|DNS RECOVERED:|FAST CONFIRM FAILED:|AUTOMATIC SWITCHING DISABLED:)' "$cycle" 2>/dev/null |
          while IFS= read -r message; do
            # Prevent literal line delimiters from corrupting event records.
            message=$(printf '%s' "$message" | tr '|' '/')
            printf '%s|%s|%s\n' "$done_at" "$message" "$router_end"
          done >> "$RG_DATA/events.tsv"
        tail -n 200 "$RG_DATA/events.tsv" > "$RG_DATA/events-$$.tmp" && mv "$RG_DATA/events-$$.tmp" "$RG_DATA/events.tsv"
      fi
      # Preserve bounded, timestamped policy failures from this *completed*
      # scheduled cycle. Historical records before this feature may only have
      # resolver-level PASS/FAIL; never infer missing policy details.
      awk -F'|' -v cycle_end="$done_at" '
        $1=="WEBUI RESOLVER IDENTITY" && NF==5 &&
          $2 ~ /^wan[0-9]+$/ && $3 ~ /^[0-9a-fA-F:.]+$/ &&
          $4 ~ /^[A-Za-z0-9_.-]+$/ && $5 ~ /^[0-9]+$/ {
            ip[$2]=$3; tls[$2]=$4; port[$2]=$5; next
          }
        $1=="WEBUI POLICY FAILURE" && NF==8 &&
        $2 ~ /^[0-9][0-9][0-9][0-9]-/ &&
        $5 ~ /^[A-Za-z][A-Za-z0-9_-]*$/ &&
        $7 ~ /^[A-Za-z0-9_-]+$/ && ($5 in ip) {
          print cycle_end "|" $2 "|" $3 "|" $4 "|" $5 "|" $6 "|" $7 "|" $8 "|" ip[$5] "|" tls[$5] "|" port[$5]
        }
      ' "$cycle" >> "$RG_DATA/history-failures.tsv" || return 1
      # Keep only the latest 8,192 failure details in volatile RAM. Unlike
      # history.tsv this is needed only for diagnostic drill-down.
      details_lines=$(wc -l < "$RG_DATA/history-failures.tsv")
      if [ "$details_lines" -gt 8192 ]; then
        tail -n 8192 "$RG_DATA/history-failures.tsv" > "$RG_DATA/history-failures-$$.tmp" &&
          mv "$RG_DATA/history-failures-$$.tmp" "$RG_DATA/history-failures.tsv" || return 1
      fi
      printf '%s\n' "$done_at" > "$RG_DATA/last-end.new.$$" && mv "$RG_DATA/last-end.new.$$" "$RG_DATA/last-end"
    fi
    # The published active roster must match the *live* WAN DNS rulelist.
    # Reading it is safe: neither operation switches pools or probes DNS.
    # Fail closed when production membership cannot be verified.
    active_members="$RG_DATA/active-members-$$"
    : > "$active_members" || return 1
    active_verified=false
    case "$current_pool" in
      preferred|filtered1|filtered2|backup[0-9]*|wanpool[0-9]*)
        if [ "$(_GetActiveWANPool_ 2>/dev/null || :)" = "$current_pool" ] &&
           _GetPoolMembers_ "$current_pool" > "$active_members" 2>/dev/null &&
           [ -s "$active_members" ]; then
          active_verified=true
        else
          : > "$active_members"
        fi
        ;;
    esac
    # Read-only configuration facts, NOT end-to-end LAN traffic tests.
    # Keep strict production forwarding validation unchanged for WAN switching.
    # A separate DNSMasq -> Unbound configuration fact is needed for recursive
    # Unbound: its lack of Stubby forwarding must not mark DNSMasq as broken.
    dnsmasq_verified=false
    dnsmasq_unbound_configured=false
    strict_dot_verified=false
    if _VerifyLANForwardingConfig_ report >/dev/null 2>&1; then
      dnsmasq_verified=true
    fi
    unbound_info=$(unbound_path)
    IFS='|' read -r unbound_present unbound_running unbound_port unbound_route unbound_upstream <<EOF_UNBOUND
$unbound_info
EOF_UNBOUND
    if [ "$unbound_route" = dnsmasq ] &&
       _VerifyDNSMasqUnboundConfig_ report >/dev/null 2>&1; then
      dnsmasq_unbound_configured=true
    fi
    if _IsStrictProductionDoT_ >/dev/null 2>&1; then
      strict_dot_verified=true
    fi
    # This snapshot is deliberately independent of the strict recovery gate.
    # The inventory is limited to the main file and explicit upstream files.
    # A skipped general include cannot prove exclusive default forwarding.
    paths_readable=false;paths_default=unknown;paths_observed=unknown
    paths_standard=0;paths_limited=false;paths_info=''
    if paths_info=$(dnsmasq_paths "${RG_WEBUI_DNSMASQ_MAIN:-$DNSMASQ_MAIN}"); then
      paths_readable=true
      IFS='|' read -r paths_observed paths_standard paths_scope <<EOF_RG_PATH_SUMMARY
$(printf '%s\n' "$paths_info" | sed -n 's/^summary|//p')
EOF_RG_PATH_SUMMARY
      if [ "$paths_scope" = 0 ]; then
        paths_default=$paths_observed
      else
        paths_limited=true
      fi
    else
      paths_info=''
    fi
    # JSON is computed in volatile files and atomically published to the WebUI.
    tmp="$RG_DATA/status-$$.tmp"
    (
      printf '{"schema":1,"source":"router","generatedEpoch":%s,' "$(number "$epoch")"
      printf '"lastStart":'; jsonq "$start"; printf ',"lastEnd":';jsonq "$done_at"
      printf ',"lastEndRouter":'; jsonq "$router_end"
      printf ',"cycleResult":';jsonq "$result"
      printf ',"pool":';jsonq "$current_pool"
      printf ',"mode":';jsonq "$mode"
      printf ',"scheduleMinutes":%s' "$(number "$interval")"
      printf ',"dnsmasqDefaultVerified":%s,"dnsmasqUnboundConfigured":%s,"strictDoTVerified":%s' "$dnsmasq_verified" "$dnsmasq_unbound_configured" "$strict_dot_verified"
      printf ',"unboundDetected":%s,"unboundRunning":%s' "$unbound_present" "$unbound_running"
      printf ',"unboundPort":';jsonq "$unbound_port"
      printf ',"unboundRoute":';jsonq "$unbound_route"
      printf ',"unboundUpstream":';jsonq "$unbound_upstream"
      printf ',"dnsmasqPathsVersion":1,"exceptionsReadable":%s' "$paths_readable"
      printf ',"dnsmasqDisplayDefault":';jsonq "$paths_default"
      printf ',"dnsmasqObservedDefault":';jsonq "$paths_observed"
      printf ',"dnsmasqPathsLimited":%s' "$paths_limited"
      printf ',"dnsmasqStandardRules":%s' "$(number "$paths_standard")"
      printf ',"pendingTransaction":%s,"recoveryHold":%s,' \
        "$( [ -e "$RG_ROOT/state/pending-transaction" ] && printf true || printf false )" \
        "$( [ -e "$RG_ROOT/state/recovery-attention" ] && printf true || printf false )"
      printf '"resolvers":['
      sep=''
      runtime_providers="$RG_RUNTIME/providers.tsv"
      if [ -f "$runtime_providers" ] && [ ! -L "$runtime_providers" ]; then
        # Runtime roster: id|address|tls_hostname|DoT_port.
        while IFS='|' read -r id ip tls dotport extra; do
          case "$id" in wan[0-9]*|google[0-9]*|backup[0-9]*|[a-zA-Z]*[0-9]) ;; *) continue ;; esac
          # The loop below never accepts arbitrary HTML; values are JSON-escaped.
          state=unknown; pass=0; fail=0
          row=$(awk -F'|' -v k="$id" '$1==k {print;exit}' "$observations")
          if [ -n "$row" ]; then
            state=$(printf '%s' "$row" | cut -d'|' -f2)
            pass=$(printf '%s' "$row" | cut -d'|' -f3)
            fail=$(printf '%s' "$row" | cut -d'|' -f4)
          fi
          printf '%s{"id":' "$sep";jsonq "$id"; printf ',"ip":';jsonq "$ip"
          printf ',"tls":';jsonq "$tls";printf ',"port":';jsonq "$dotport"
          printf ',"state":';jsonq "$state";printf ',"policyPass":%s,"policyFail":%s}' "$(number "$pass")" "$(number "$fail")"
          sep=,
        done < "$runtime_providers"
      elif [ -f "$providers" ] && [ ! -L "$providers" ]; then
        while IFS='|' read -r id ip tls legacy_port dotport extra; do
          case "$id" in wan[0-9]*) ;; *) continue ;; esac
          state=unknown; pass=0; fail=0
          row=$(awk -F'|' -v k="$id" '$1==k {print;exit}' "$observations")
          if [ -n "$row" ]; then
            state=$(printf '%s' "$row" | cut -d'|' -f2)
            pass=$(printf '%s' "$row" | cut -d'|' -f3)
            fail=$(printf '%s' "$row" | cut -d'|' -f4)
          fi
          printf '%s{"id":' "$sep";jsonq "$id"; printf ',"ip":';jsonq "$ip"
          printf ',"tls":';jsonq "$tls";printf ',"port":';jsonq "$dotport"
          printf ',"state":';jsonq "$state";printf ',"policyPass":%s,"policyFail":%s}' "$(number "$pass")" "$(number "$fail")"
          sep=,
        done < "$providers"
      fi
      # Verified active non-preferred members, with observations from this
      # completed cycle. An unobserved member is never labelled healthy.
      printf '],"activePoolVerified":%s,"activeResolvers":[' "$active_verified"
      sep=''
      while IFS='|' read -r id ip tls dotport extra; do
        [ -n "$id" ] && [ -n "$ip" ] && [ -n "$tls" ] || continue
        row=$(awk -F'|' -v k="$id" '$1==k {print;exit}' "$observations")
        state=unknown; pass=0; fail=0
        if [ -n "$row" ]; then
          state=$(printf '%s' "$row" | cut -d'|' -f2)
          pass=$(printf '%s' "$row" | cut -d'|' -f3)
          fail=$(printf '%s' "$row" | cut -d'|' -f4)
        fi
        printf '%s{"id":' "$sep";jsonq "$id";printf ',"ip":';jsonq "$ip"
        printf ',"tls":';jsonq "$tls";printf ',"port":';jsonq "$dotport"
        printf ',"state":';jsonq "$state"
        printf ',"policyPass":%s,"policyFail":%s}' "$(number "$pass")" "$(number "$fail")"
        sep=,
      done < "$active_members"
      printf '],"exceptions":['
      sep=''
      printf '%s\n' "$paths_info" | while IFS='|' read -r kind domain upstream source; do
        [ "$kind" = rule ] || continue
        printf '%s{"domain":' "$sep";jsonq "$domain";printf ',"upstream":';jsonq "$upstream"
        printf ',"source":';jsonq "$source";printf '}'
        sep=,
      done
      printf '],"events":['
      sep=''
      if [ -f "$RG_DATA/events.tsv" ] && [ ! -L "$RG_DATA/events.tsv" ]; then
        tail -n 24 "$RG_DATA/events.tsv" | while IFS='|' read -r at event router_at; do
          printf '%s{"at":' "$sep";jsonq "$at";printf ',"message":';jsonq "$event"
          printf ',"routerAt":';jsonq "$router_at";printf '}'
          sep=,
        done
      fi
      printf ']}'
    ) > "$tmp" || return 1
    mv "$tmp" "$RG_DATA/status.htm" || return 1
    # History is aggregated in one awk process; avoid forking an awk per row.
    # Worst-of-bucket states prevent masking real failures. The underlying RAM
    # history still retains one observation per resolver per completed cycle.
    tmp="$RG_DATA/history-$$.tmp"
    (
      printf '{"schema":1,"buckets":['
      if [ -f "$RG_DATA/history.tsv" ] && [ ! -L "$RG_DATA/history.tsv" ]; then
        LC_ALL=C awk -F'|' '
          function emit(bucket,id,state,n,fail,unknown,ip,tls,port,legacy) {
            if (commas++) printf ","
            printf "{\"at\":\"%s\",\"id\":\"%s\",\"state\":\"%s\",\"samples\":%d,\"failures\":%d,\"unknowns\":%d,\"ip\":\"%s\",\"tls\":\"%s\",\"port\":\"%s\",\"legacy\":%s}",bucket,id,state,n,fail,unknown,ip,tls,port,legacy
          }
          (NF==4 || NF==3 || NF==7) && $1 ~ /^[0-9][0-9][0-9][0-9]-/ &&
          $2 ~ /^wan[0-9]+$/ && $3 ~ /^(ok|fail|unknown)$/ {
            # Old observations only contain wanN: their actual endpoint is
            # unrecoverable after roster changes. Keep them, but never attach
            # them to any current resolver identity.
            legacy=NF!=7
            if (!legacy && ($5 !~ /^[0-9a-fA-F:.]+$/ ||
                            $6 !~ /^[A-Za-z0-9_.-]+$/ ||
                            $7 !~ /^[0-9]+$/)) next
            t=substr($1,1,13)
            half=substr($1,15,2)+0 < 30 ? "00" : "30"
            bucket=t ":" half ":00Z"
            scope=legacy?("old:"$2):("endpoint:"tolower($5)"|"tolower($6)"|"$7)
            key=bucket SUBSEP scope
            if (!(key in seen)) {
              seen[key]=1; keys[++count]=key; bs[key]=bucket; ids[key]=$2
              ips[key]=legacy?"":$5; hosts[key]=legacy?"":$6
              ports[key]=legacy?"":$7; old[key]=legacy?"true":"false"
            }
            n[key]++; if($3=="fail") f[key]++; else if($3=="unknown") u[key]++
          }
          END {
            for (i=1;i<=count;i++) {
              key=keys[i]; state=f[key]>0?"fail":(u[key]>0?"unknown":"ok")
              emit(bs[key],ids[key],state,n[key],f[key],u[key],ips[key],hosts[key],ports[key],old[key])
            }
          }
        ' "$RG_DATA/history.tsv"
      fi
      printf ']}'
    ) > "$tmp" || return 1
    mv "$tmp" "$RG_DATA/history.htm" || return 1
    _RGWebConfig_ snapshot || err "unable to publish configuration snapshot"
    # The active roster is only needed until status.htm is assembled. If
    # cleanup fails, keep the exit trap armed rather than leaking on success.
    rm -f "$cycle" "$observations" "$active_members" \
      "$RG_DATA"/status-"$$".tmp "$RG_DATA"/history-"$$".tmp \
      "$RG_DATA"/events-"$$".tmp "$RG_DATA"/history-failures-"$$".tmp \
      "$RG_DATA"/trim-count.new."$$" "$RG_DATA"/last-end.new."$$" || return 1
    trap - EXIT HUP INT TERM
    return 0
  }

  # Only the page bearing our own marker + title can be reused or removed.
  find_slot() {
    i=1
    while [ "$i" -le 20 ]; do
      page="user${i}.asp"
      title="$RG_WEB/user${i}.title"
      if [ -f "$title" ] && [ "$(cat "$title")" = "$RG_TITLE" ]; then
        if [ -f "$RG_WEB/$page" ] && grep -Fq "$RG_MARKER" "$RG_WEB/$page"; then
          say "$page"; return 0
        fi
        err 'ResolvGuard-titled page has an unexpected body; refusing to replace'; return 1
      fi
      i=$((i+1))
    done
    i=1
    while [ "$i" -le 20 ]; do
      if [ ! -e "$RG_WEB/user${i}.asp" ] && [ ! -e "$RG_WEB/user${i}.title" ]; then
        say "user${i}.asp"; return 0
      fi
      i=$((i+1))
    done
    err 'all Merlin user page slots occupied'; return 1
  }
  lock_menu() {
    [ -d "$RG_WEB" ] && [ -d "$(dirname "$RG_MENU")" ] || return 1
    exec 9> "$RG_LOCK" || return 1
    flock -x 9 || return 1
  }
  unlock_menu() { flock -u 9 || :; }
  # Caller owns /tmp/addonwebui.lock, shared with MerlinAU and other add-ons.
  rewrite_menu() {
    action="$1";page="$2"
    if [ ! -f "$RG_MENU_TMP" ]; then
      [ -f "$RG_MENU" ] || return 1
      cp -p "$RG_MENU" "$RG_MENU_TMP" || return 1
    fi
    staged="$RG_MENU_TMP.resolvguard.$$"
    # Drop only the exact ResolvGuard tab (including the old Administration
    # location); preserve every other existing addon and firmware menu entry.
    awk -v target="$page" -v action="$action" '
      index($0,"tabName: \"ResolvGuard\"") && $0 ~ /url: \"user[0-9]+[.]asp\"/ {next}
      {print}
      action=="add" && index($0,"url: \"Advanced_WAN_Content.asp\"") {
        print "{url: \""target"\", tabName: \"ResolvGuard\"},"; inserted=1
      }
      END {if(action=="add" && !inserted)exit 4}
    ' "$RG_MENU_TMP" > "$staged" || { rm -f "$staged"; return 1; }
    cp -p "$RG_MENU_TMP" "$RG_MENU_TMP.bak.resolvguard.$$" || { rm -f "$staged"; return 1; }
    mv "$staged" "$RG_MENU_TMP" || return 1
    umount "$RG_MENU" 2>/dev/null || :
    if ! mount -o bind "$RG_MENU_TMP" "$RG_MENU"; then
      # An attempted rollback is safer than leaving the firmware menu detached.
      mv "$RG_MENU_TMP.bak.resolvguard.$$" "$RG_MENU_TMP" || :
      mount -o bind "$RG_MENU_TMP" "$RG_MENU" 2>/dev/null || :
      err 'menu bind mount failed; prior menu restored where possible'
      return 1
    fi
    rm -f "$RG_MENU_TMP.bak.resolvguard.$$"
  }

  mount_page() {
    [ -f "$RG_ASSETS/ResolvGuard.asp" ] && [ ! -L "$RG_ASSETS/ResolvGuard.asp" ] || { err 'ASP missing or symlink'; return 1; }
    lock_menu || { err 'unable to acquire MerlinAU-compatible WebUI lock'; return 1; }
    page=$(find_slot) || { unlock_menu; return 1; }
    # Do not alter the existing live page when firmware lacks the WAN anchor.
    menu_source="$RG_MENU_TMP"
    [ -f "$menu_source" ] || menu_source="$RG_MENU"
    if ! grep -F 'url: "Advanced_WAN_Content.asp"' "$menu_source" >/dev/null 2>&1; then
      err 'WAN Internet Connection menu anchor not found; old page/menu left unchanged'
      unlock_menu
      return 1
    fi
    # The firmware WebUI is volatile; persistent source is in /jffs/addons.
    cp "$RG_ASSETS/ResolvGuard.asp" "$RG_WEB/$page" || { unlock_menu; return 1; }
    printf '%s\n' "$RG_TITLE" > "$RG_WEB/${page%.asp}.title" || { unlock_menu; return 1; }
    dir="$RG_WEB/ResolvGuard"
    if [ -L "$dir" ] || { [ -e "$dir" ] && [ ! -d "$dir" ]; }; then
      err 'unsafe asset directory';unlock_menu; return 1
    fi
    mkdir -p "$dir" "$RG_DATA" || { unlock_menu; return 1; }
    # Link owned, read-only dashboard feeds (JSON plus bounded history TSV);
    # never expose config/settings or credentials.
    for name in status.htm history.htm history-records.htm history-failures.htm manual.htm dnssec.htm config.htm config-action.htm; do
      if [ -e "$dir/$name" ] && [ ! -L "$dir/$name" ]; then
        err 'refusing to replace non-owned web asset';unlock_menu; return 1
      fi
      source_file="$RG_DATA/$name"
      case "$name" in
        history-records.htm) source_file="$RG_DATA/history.tsv" ;;
        history-failures.htm) source_file="$RG_DATA/history-failures.tsv" ;;
      esac
      ln -sf "$source_file" "$dir/$name" || { unlock_menu; return 1; }
    done
    # Retire only the legacy link pointing to our old two-file installation.
    if [ -L "$dir/dashboard.htm" ] &&
       [ "$(readlink "$dir/dashboard.htm")" = "$RG_ROOT/webui/dashboard.htm" ]; then
      rm -f "$dir/dashboard.htm" || { unlock_menu;return 1; }
    fi
    rewrite_menu add "$page"
    rc=$?
    unlock_menu
    if [ "$rc" -eq 0 ]; then say "Mounted ResolvGuard at /$page (JSON: /ext/ResolvGuard/status.htm)";fi
    return "$rc"
  }

  unmount_page() {
    lock_menu || { err 'unable to acquire WebUI lock'; return 1; }
    # Do not accidentally allocate a free slot on uninstall.
    found=''
    for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
      if [ -f "$RG_WEB/user$n.title" ] && [ "$(cat "$RG_WEB/user$n.title")" = "$RG_TITLE" ]; then
        if [ -f "$RG_WEB/user$n.asp" ] && grep -Fq "$RG_MARKER" "$RG_WEB/user$n.asp"; then
          found="user$n.asp";break
        else
          err 'owned title but mismatched HTML; refusing cleanup';unlock_menu; return 1
        fi
      fi
    done
    if [ -n "$found" ]; then
      rewrite_menu remove "$found" || { unlock_menu; return 1; }
      rm -f "$RG_WEB/$found" "$RG_WEB/${found%.asp}.title" || { unlock_menu; return 1; }
    fi
    for name in status.htm history.htm history-records.htm history-failures.htm manual.htm dnssec.htm config.htm config-action.htm; do
      source_file="$RG_DATA/$name"
      case "$name" in
        history-records.htm) source_file="$RG_DATA/history.tsv" ;;
        history-failures.htm) source_file="$RG_DATA/history-failures.tsv" ;;
      esac
      if [ -L "$RG_WEB/ResolvGuard/$name" ] && [ "$(readlink "$RG_WEB/ResolvGuard/$name")" = "$source_file" ]; then
        rm -f "$RG_WEB/ResolvGuard/$name"
      fi
    done
    if [ -L "$RG_WEB/ResolvGuard/dashboard.htm" ] &&
       [ "$(readlink "$RG_WEB/ResolvGuard/dashboard.htm")" = "$RG_ROOT/webui/dashboard.htm" ]; then
      rm -f "$RG_WEB/ResolvGuard/dashboard.htm" || { unlock_menu;return 1; }
    fi
    rmdir "$RG_WEB/ResolvGuard" 2>/dev/null || :
    unlock_menu
    say 'ResolvGuard WebUI unmounted (production DNS untouched)'
  }

  case "${1:-help}" in
    publish) publish ;;
    bootstrap) _BootstrapExistingWebUI_ ;;
    mount) mount_page && _RGServiceHookUpdate_ install ;;
    unmount) _RGServiceHookUpdate_ remove && unmount_page ;;
    startup)
      i=0
      while [ "$i" -lt 6 ]; do
        if [ -d "$RG_WEB" ] && [ -f "$RG_MENU" ] && mount_page && _RGServiceHookUpdate_ install; then
          publish || :
          exit 0
        fi
        i=$((i+1));sleep 10
      done
      err 'startup mount deferred; run webui mount manually'
      exit 1 ;;
    status)
      if [ -f "$RG_DATA/status.htm" ]; then cat "$RG_DATA/status.htm";printf '\n'
      else err 'no completed snapshot; run publish after a scheduled check';exit 1;fi ;;
    manual-run) _RGManual_ run ;;
    manual-status) _RGManual_ status ;;
    dnssec-run) _RGWebDNSSEC_ run ;;
    dnssec-status) _RGWebDNSSEC_ status ;;
    *) say 'Usage: sh resolvguard.sh webui [bootstrap|mount|unmount|publish|startup|status|config-snapshot|manual-run|manual-status|dnssec-run|dnssec-status]' ;;
  esac

)
# RESOLVGUARD WEBUI INLINE END
_ScheduleStartup_() {
  _RequireGatewayRole_ || { _Say_ 'SKIP: unsupported router role; startup registration disabled.'; return 0; }
  # Background migration/registration even on legacy script-only upgrades.
  # Retry while boot is bringing up networking and /www, never block DNS recovery.
  (
    attempt=0
    while [ "$attempt" -lt 6 ]; do
      if _BootstrapExistingWebUI_; then exit 0; fi
      attempt=$((attempt+1))
      sleep 10
    done
    exit 1
  ) > /tmp/resolvguard-webui-startup.log 2>&1 &
  [ -r "$SCHEDULE_MARKER" ] || { _Say_ 'Startup: schedule not enabled; nothing to do'; return 0; }
  _RegisterScheduleCron_ || return 1
  # No writes to production DNS or automatic health checks during boot.
  _ReconcileBootState_ || :
  _Say_ 'Startup: ResolvGuard cron registration restored, WAN left untouched.'
}

# Bound volatile scheduled-log growth without writing to JFFS.
_RotateScheduleLog_() {
  local file size staged
  file="$RUNTIME/scheduled.log"
  [ -f "$file" ] || return 0
  size="$(wc -c < "$file" | tr -d ' ')"
  case "$size" in ''|*[!0-9]*) return 0;; esac
  [ "$size" -gt 262144 ] || return 0
  staged="$RUNTIME/scheduled-log-trim-$$"
  tail -n 300 "$file" > "$staged" && cat "$staged" > "$file"
  rm -f "$staged"
}

# Record monitoring-only as an operating-mode transition, not a per-minute
# health event. This volatile marker never changes WAN configuration or
# persists to flash; the dashboard separately shows the current mode.
_ReportScheduledSwitchingMode_() {
  local state previous staged marker
  marker="$RUNTIME/switching-mode-notice"
  [ ! -L "$marker" ] || return 1
  if [ -f "$AUTO_FAILOVER_MARKER" ] && [ ! -L "$AUTO_FAILOVER_MARKER" ]; then
    state=automatic
  elif [ -f "$SCHEDULE_MARKER" ] && [ ! -L "$SCHEDULE_MARKER" ] &&
       [ ! -e "$AUTO_FAILOVER_MARKER" ] && [ ! -L "$AUTO_FAILOVER_MARKER" ]; then
    state=monitoring
  else
    state=hold
  fi
  previous=''
  [ ! -r "$marker" ] || previous="$(cat "$marker" 2>/dev/null)"
  [ "$previous" != "$state" ] || return 0
  staged="$marker.new.$$"
  [ ! -e "$staged" ] && [ ! -L "$staged" ] || return 1
  (umask 077; printf '%s\n' "$state" > "$staged") &&
    mv "$staged" "$marker" || { rm -f "$staged"; return 1; }
  [ "$state" != monitoring ] ||
    _Say_ 'AUTOMATIC SWITCHING DISABLED: Monitoring Only; no WAN change.'
}

_RunScheduledCheck_() {
  local outcome
  _RequireGatewayRole_ || { _Say_ 'SKIP: unsupported router role; no DNS checks or switching.'; return 0; }
  [ -r "$SCHEDULE_MARKER" ] || { _Say_ 'SKIP: monitoring schedule not enabled'; return 0; }
  if _MaintenancePriorityPending_; then
    _Say_ 'SKIP: interactive DNS maintenance has priority; scheduled check deferred.'
    return 0
  fi
  # An administrator may switch to recursive Unbound after granting automatic
  # WAN switching. Revoke the old grant, keeping the schedule and DNS checks.
  if [ -e "$AUTO_FAILOVER_MARKER" ] && _RecursiveUnboundProduction_; then
    if _AcquireWANLock_; then
      if [ -f "$AUTO_FAILOVER_MARKER" ] && [ ! -L "$AUTO_FAILOVER_MARKER" ] &&
         _RecursiveUnboundProduction_; then
        if rm -f "$AUTO_FAILOVER_MARKER"; then
          _LogEvent_ notice 'MONITORING ONLY: recursive Unbound active; automatic WAN switching authorization revoked' >/dev/null
        else
          _Fail_ 'Unable to revoke automatic WAN authorization in recursive mode'
        fi
      fi
      _ReleaseWANLock_ >/dev/null 2>&1 || :
    fi
  fi
  _RotateScheduleLog_ || :
  _Say_ "SCHEDULE UTC: $(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || _Say_ 'clock-unavailable')"
  _CheckBootReadiness_ || return 0
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -e "$RECOVERY_HOLD" ] || {
    _Say_ 'SKIP: unresolved WAN transaction or recovery hold; no WAN switching'; return 0;
  }
  RG_WEBUI_RECORD_POLICY_FAILURES=1
  if _RunDNSHealthCheck_ scheduled; then outcome=0
  else outcome=$?
  fi
  RG_WEBUI_RECORD_POLICY_FAILURES=0
  _ReportScheduledSwitchingMode_ || :
  # Optional DNSSEC evidence has a separate RAM-only cadence and cannot
  # change ordinary health-check results, counters or failover decisions.
  if [ -f "$DNSSEC_MONITOR_MARKER" ] || [ -L "$DNSSEC_MONITOR_MARKER" ]; then
    _RunScheduledDNSSECMonitor_ auto || _Say_ 'DNSSEC MONITOR: failed; ordinary monitoring result unaffected.'
  fi
  # Preserve UTC for history and give the WebUI the router's actual local
  # clock and UTC offset at completion (independent of the viewing browser).
  _Say_ "SCHEDULE UTC END: $(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || _Say_ 'clock-unavailable') result=$outcome routerTime=$(date '+%Y-%m-%dT%H:%M:%S%z' 2>/dev/null || _Say_ 'clock-unavailable')"
  # Publish only after a completed scheduled evaluation; never alter DNS outcomes.
  if [ -f "$ROOT/ResolvGuard.asp" ] && [ ! -L "$ROOT/ResolvGuard.asp" ]; then
    _RGWebUI_ publish >/dev/null 2>&1 || :
  fi
  return "$outcome"
}

_ManageScheduledMonitoring_() {
  case "${1:-status}" in
    status) _ShowScheduleStatus_ ;;
    enable) _EnableScheduledMonitoring_ ;;
    disable) _DisableScheduledMonitoring_ ;;
    logs) if [ -r "$RUNTIME/scheduled.log" ]; then tail -n 80 "$RUNTIME/scheduled.log"; else _Say_ 'No scheduled health-check log yet'; fi ;;
    *) _Fail_ 'Usage: schedule [status|enable|disable|logs]'; return 2 ;;
  esac
}

# The recurring monitoring toggle remains in Monitoring Settings. This uses the
# exact scheduler enable/disable helpers and confirmation safeguards from v0.1.8.45.
_ToggleRecurringMonitoring_() {
  local prompt
  if [ -r "$SCHEDULE_MARKER" ]; then
    if [ -r "$AUTO_FAILOVER_MARKER" ]; then
      prompt='Disable recurring DNS monitoring and automatic failover?'
    else
      prompt='Disable recurring DNS monitoring?'
    fi
    if _ConfirmYesNo_ "$prompt" quiet; then
      _DisableScheduledMonitoring_
    fi
  else
    _EnableScheduledMonitoring_
  fi
}

_ShowMonitoringDiagnosticsMenu_() {
  local choice
  while :; do
    _ShowHeader_ 'Monitoring, Diagnostics & Logs'
    _PrintMenuItem_ ss 'Show Schedule and Recovery Status'
    _PrintMenuItem_ lo 'View Recent Scheduled Check Log'
    _PrintMenuItem_ dp 'Show Discovered Providers and Resolver Pools'
    _PrintMenuItem_ ds 'Run DNSSEC Validation Diagnostics (Read Only)'
    _PrintMenuItem_ ts 'Full Technical Status'
    _PrintMenuItem_ e 'Back'
    _PrintMenuFooter_
    IFS= read -r choice || return 0
    choice="$(_NormalizeMenuChoice_ "$choice")"
    printf '\n'
    case "$choice" in
      SS) _ShowScheduleStatus_; _PromptEnter_ ;;
      LO) _ManageScheduledMonitoring_ logs; _PromptEnter_ ;;
      DP) _ShowDiscoveredProvidersAndPools_; _PromptEnter_ ;;
      DS) _RunDNSSECDiagnostics_ all; _PromptEnter_ ;;
      TS) _ShowStatus_; _PromptEnter_ ;;
      E|EXIT) return 0 ;;
      *) _ShowInvalidSelection_ ;;
    esac
  done
}

# Color only interactive terminals.
_SetMenuPalette_() {
  RG_RESET=''; RG_BOLD=''; RG_GREEN=''; RG_YELLOW=''
  RG_RED=''; RG_CYAN=''; RG_WHITE=''
  if [ -t 1 ] && [ "${TERM:-dumb}" != dumb ] && [ -z "${NO_COLOR:-}" ]; then
    RG_ESC="$(printf '\033')"
    RG_RESET="${RG_ESC}[0m"
    RG_BOLD="${RG_ESC}[1m"
    RG_GREEN="${RG_ESC}[1;32m"
    RG_YELLOW="${RG_ESC}[1;33m"
    RG_RED="${RG_ESC}[1;31m"
    RG_CYAN="${RG_ESC}[1;36m"
    RG_WHITE="${RG_ESC}[1;37m"
  fi
}

_PrintMenuRule_() { _Say_ '----------------------------------------------------------------'; }

_ShowLogo_() {
  local logo_version
  logo_version="v$SCRIPT_VERSION"
  if [ "$UPDATE_CHANNEL" = development ]; then
    logo_version="${logo_version}_${SCRIPT_VERSTAG} [dev]"
  fi
  printf '\n%s' "$RG_YELLOW"
  cat <<'RG_LOGO'
    ____                 _      ____                     _
   |  _ \ ___  ___  ___ | |_   / ___|_   _  __ _ _ __ __| |
   | |_) / _ \/ __|/ _ \| \ \ / |  _| | | |/ _` | '__/ _` |
   |  _ <  __/\__ \ (_) | |\ V /|_| | |_| | (_| | | | (_| |
   |_| \_\___||___/\___/|_| \_/\____|\__,_|\__,_|_|  \__,_|
RG_LOGO
  printf '%*s%s%s%s\n' "$((59-${#logo_version}))" '' "$RG_GREEN" "$logo_version" "$RG_RESET"
  rg_banner='======== Intelligent DNS Monitoring & Failover ========'
  rg_pad=$(((64 - ${#rg_banner}) / 2))
  printf '\n%*s%s%s%s\n\n' "$rg_pad" '' "$RG_YELLOW" "$rg_banner" "$RG_RESET"
}

_ShowMenuState_() {
  local label colour profile pool
  profile="$(nvram get dnspriv_profile 2>/dev/null || :)"
  case "$profile" in
    1) label='Strict (Authenticated TLS)'; colour="$RG_GREEN" ;;
    0) label='Opportunistic'; colour="$RG_RED" ;;
    *) label='Unknown'; colour="$RG_YELLOW" ;;
  esac
  printf '  %-24s%s%s%s\n' 'DNS Privacy Profile:' "$colour" "$label" "$RG_RESET"
  if [ -r "$PREF_RULELIST" ]; then
    if ! pool="$(_GetWANLockDisplay_ 2>/dev/null)"; then
      pool="$(_GetActiveWANPool_ 2>/dev/null)" || pool='EXTERNAL / UNVERIFIED'
    fi
  else
    pool='Not enrolled'
  fi
  printf '  %-24s%s%s%s\n' 'Active WAN DNS Pool:' "$RG_CYAN" "$pool" "$RG_RESET"
  if [ ! -r "$SCHEDULE_MARKER" ]; then
    printf '  %-24s%sINACTIVE%s\n' 'Operating Mode:' "$RG_YELLOW" "$RG_RESET"
  elif _CheckAutomaticFailoverAuthorization_ >/dev/null 2>&1; then
    printf '  %-24s%sAUTOMATIC FAILOVER%s\n' 'Operating Mode:' "$RG_GREEN" "$RG_RESET"
  else
    printf '  %-24s%sMONITORING ONLY%s\n' 'Operating Mode:' "$RG_YELLOW" "$RG_RESET"
  fi
  if [ -r "$SCHEDULE_MARKER" ]; then
    printf '  %-24s%sEVERY %s MIN%s\n' 'Scheduled DNS Checks:' "$RG_GREEN" "$SCHEDULE_INTERVAL_MINUTES" "$RG_RESET"
  else
    printf '  %-24s%sDISABLED%s\n' 'Scheduled DNS Checks:' "$RG_YELLOW" "$RG_RESET"
  fi
  if [ -r "$SCHEDULE_MARKER" ] && [ -r "$AUTO_FAILOVER_MARKER" ] && ! _RecursiveUnboundProduction_; then
    if _CheckAutomaticFailoverAuthorization_ >/dev/null 2>&1; then
      printf '  %-24s%sAUTHORIZED%s\n' 'Unattended Switching:' "$RG_GREEN" "$RG_RESET"
    else
      printf '  %-24s%sPOLICY SAFETY HOLD%s\n' 'Unattended Switching:' "$RG_YELLOW" "$RG_RESET"
    fi
  else
    printf '  %-24s%sDISABLED / NOT AUTHORIZED%s\n' 'Unattended Switching:' "$RG_RED" "$RG_RESET"
  fi
}

# An interactive SSH menu can remain open while the separate WebUI process
# updates settings.conf. Refresh its in-memory values on each menu redraw;
# merely waiting for input must not own a config/WAN lock or mask a web save.
_RefreshMenuConfiguration_() {
  [ -f "$SETTINGS" ] && [ ! -L "$SETTINGS" ] && [ -r "$SETTINGS" ] || return 1
  . "$SETTINGS"
}
_ShowHeader_() {
  local section
  section="${1:-Main Menu}"
  _RefreshMenuConfiguration_ || :
  _SetMenuPalette_
  if [ -t 1 ] && [ "${TERM:-dumb}" != dumb ]; then
    printf '\033[2J\033[H'
  fi
  _ShowLogo_
  printf '%s' "$RG_WHITE"
  _PrintMenuRule_
  _ShowMenuState_
  _PrintMenuRule_
  if [ "$section" != 'Main Menu' ]; then
    printf '  %s%s%s\n' "$RG_BOLD" "$section" "$RG_RESET"
    _PrintMenuRule_
  fi
}

_ShowSetupStep_() {
  printf '\n  %s%s%s%s  %s%s%s\n' \
    "$RG_CYAN" "$RG_BOLD" "$1/3" "$RG_RESET" "$RG_BOLD" "$2" "$RG_RESET"
  printf '  %s\n' '------------------------------------------------------------'
}

_UpperMenuKeyChar_() {
  case "$1" in
    a|A) printf 'A' ;;
    b|B) printf 'B' ;;
    c|C) printf 'C' ;;
    d|D) printf 'D' ;;
    e|E) printf 'E' ;;
    f|F) printf 'F' ;;
    g|G) printf 'G' ;;
    h|H) printf 'H' ;;
    i|I) printf 'I' ;;
    j|J) printf 'J' ;;
    k|K) printf 'K' ;;
    l|L) printf 'L' ;;
    m|M) printf 'M' ;;
    n|N) printf 'N' ;;
    o|O) printf 'O' ;;
    p|P) printf 'P' ;;
    q|Q) printf 'Q' ;;
    r|R) printf 'R' ;;
    s|S) printf 'S' ;;
    t|T) printf 'T' ;;
    u|U) printf 'U' ;;
    v|V) printf 'V' ;;
    w|W) printf 'W' ;;
    x|X) printf 'X' ;;
    y|Y) printf 'Y' ;;
    z|Z) printf 'Z' ;;
    *) printf '%s' "$1" ;;
  esac
}

_NormalizeMenuChoice_() {
  local token first second
  token="$1"
  case "$token" in
    '') return 0 ;;
    [Ee][Xx][Ii][Tt]) printf 'EXIT' ;;
    ?) _UpperMenuKeyChar_ "$token" ;;
    ??)
      first="${token%?}"
      second="${token#?}"
      _UpperMenuKeyChar_ "$first"
      _UpperMenuKeyChar_ "$second"
      ;;
    *) printf '%s' "$token" ;;
  esac
}

_PrintMenuItem_() {
  printf '\n\n  %s%2s%s.  %s' "$RG_GREEN" "$1" "$RG_RESET" "$2"
}

_PrintMenuNote_() { printf '\n       [%s]' "$1"; }

_PrintMenuFooter_() {
  printf '\n'
  _PrintMenuRule_
  printf '\nEnter selection:  '
}

_PromptEnter_() {
  printf '\nPress <Enter> to continue...'
  IFS= read -r _rg_pause || :
}

_ShowInvalidSelection_() {
  printf '\n%sINVALID selection.%s Please try again.\n' "$RG_RED" "$RG_RESET"
  _PromptEnter_
}

_InstallLauncher_() {
  local dest tmp
  case "$INSTALL_ROOT" in *[!A-Za-z0-9_./-]*|'')
    _Fail_ 'Unsafe install path for shell launcher'; return 1;; esac
  if [ ! -d "$LAUNCH_DIR" ] || [ ! -w "$LAUNCH_DIR" ]; then
    _Say_ "NOTICE: Launcher directory unavailable: $LAUNCH_DIR"
    _Say_ "Launch manually: sh $INSTALL_ROOT/resolvguard.sh"
    return 0
  fi
  dest="$LAUNCH_DIR/resolvguard"
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    if [ ! -L "$dest" ] && [ -f "$dest" ] &&
       grep -Fx '# ResolvGuard-owned launcher' "$dest" >/dev/null 2>&1 &&
       grep -Fx "exec /bin/sh $INSTALL_ROOT/resolvguard.sh \"\$@\"" "$dest" >/dev/null 2>&1; then
      _Say_ "Launcher already installed: $dest"
      return 0
    fi
    _Say_ "NOTICE: Existing command left untouched: $dest"
    return 0
  fi
  tmp="$dest.new.$$"
  [ ! -e "$tmp" ] && [ ! -L "$tmp" ] || {
    _Fail_ 'Temporary launcher path already exists'; return 1; }
  ( umask 077; set -C; {
      printf '%s\n' '#!/bin/sh' '# ResolvGuard-owned launcher'
      printf 'exec /bin/sh %s/resolvguard.sh "$@"\n' "$INSTALL_ROOT"
    } > "$tmp" ) || { rm -f "$tmp"; _Fail_ 'Unable to write launcher'; return 1; }
  chmod 755 "$tmp" || { rm -f "$tmp"; _Fail_ 'Unable to set launcher permissions'; return 1; }
  if ! ln "$tmp" "$dest" 2>/dev/null; then
    rm -f "$tmp"
    _Say_ "NOTICE: Launcher path already exists or cannot be created; left untouched: $dest"
    return 0
  fi
  rm -f "$tmp" || _Say_ "NOTICE: Temporary launcher file needs cleanup: $tmp"
  _Say_ "Installed launcher: $dest"
  case ":$PATH:" in *":$LAUNCH_DIR:"*) _Say_ 'You can launch the SSH menu with: resolvguard' ;;
    *) _Say_ "Launch with: $dest (add $LAUNCH_DIR to PATH for short command)" ;;
  esac
}


# Required fields retry on blank. e/exit is a deliberate cancellation unless
# the caller is selecting from a menu which includes an e/exit option.
_Ask_() {
  local label default mode choice
  label="$1"; default="${2:-}"; mode="${3:-field}"
  _SetMenuPalette_
  while :; do
    if [ -n "$default" ]; then
      printf '\n  %s%s%s %s[%s]%s: ' "$RG_BOLD" "$label" "$RG_RESET" "$RG_CYAN" "$default" "$RG_RESET"
    else
      printf '\n  %s%s%s: ' "$RG_BOLD" "$label" "$RG_RESET"
    fi
    IFS= read -r choice || return 1
    [ -n "$choice" ] || choice="$default"
    case "$(_NormalizeMenuChoice_ "$choice")" in
      E|EXIT)
        if [ "$mode" = choice ]; then
          RG_ANSWER="$choice"
          return 0
        fi
        _Say_ '  Cancelled by user.'
        return 2 ;;
    esac
    if [ -z "$choice" ]; then
      _Say_ '  A value is required. Enter e/exit to cancel.'
      continue
    fi
    RG_ANSWER="$choice"
    return 0
  done
}

# Validate individual interactive fields before moving to the next prompt.
# The unchanged saved-configuration validators remain authoritative.
_AskValidated_() {
  local label default validator uppercase
  label="$1"; default="$2"; validator="$3"; uppercase="${4:-}"
  while :; do
    _Ask_ "$label" "$default" || return 1
    if [ "$uppercase" = upper ]; then
      RG_ANSWER="$(printf '%s' "$RG_ANSWER" | tr 'abcdefghijklmnopqrstuvwxyz' 'ABCDEFGHIJKLMNOPQRSTUVWXYZ')"
    fi
    if "$validator" "$RG_ANSWER"; then return 0; fi
    _Say_ '  Invalid value. Please try again, or enter e/exit to cancel.'
  done
}

_IsValidBackupProviderID_() {
  _IsValidID_ "$1" || return 1
  case "$1" in wan[0-9]*) return 1 ;; *) return 0 ;; esac
}

_IsInspectorRecordChoice_() {
  case "$1" in A|AAAA|BOTH) return 0 ;; *) return 1 ;; esac
}

_IsInspectorInput_() { _NormalizeProbeHostname_ "$1" >/dev/null 2>&1; }

_IsSafeToken_() {
  case "$1" in ''|*[!A-Za-z0-9_.:@/+?%=-]*) return 1;; *) return 0;; esac
}

_CheckConfigurationSafety_() {
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
    [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ] || {
      _Fail_ 'Resolve the interrupted WAN transaction before editing configuration'; return 1; }
  if [ -s "$PREF_RULELIST" ]; then
    [ "$(_GetActiveWANPool_ 2>/dev/null)" = preferred ] || {
      _Fail_ 'Restore preferred WAN DNS before editing configuration'; return 1; }
  fi
}

_CommitConfigurationLocked_() {
  local file1 stage1 file2 stage2 backup1 backup2 old_interval report ok
  file1="$1"; stage1="$2"; file2="${3:-}"; stage2="${4:-}"
  [ -f "$file1" ] && [ ! -L "$file1" ] && [ -f "$stage1" ] && [ ! -L "$stage1" ] || return 1
  if [ -n "$file2" ]; then
    [ -f "$file2" ] && [ ! -L "$file2" ] && [ -f "$stage2" ] && [ ! -L "$stage2" ] || return 1
  fi
  backup1="$file1.rg-backup.$$"; backup2=''
  [ ! -e "$backup1" ] && [ ! -L "$backup1" ] || return 1
  cp -p "$file1" "$backup1" || return 1
  if [ -n "$file2" ]; then
    backup2="$file2.rg-backup.$$"
    if [ -e "$backup2" ] || [ -L "$backup2" ] || ! cp -p "$file2" "$backup2"; then
      rm -f "$backup1"; return 1
    fi
  fi
  old_interval="$SCHEDULE_INTERVAL_MINUTES"
  report="$RUNTIME/config-validation-$$"
  ok=1
  chmod 600 "$stage1" && mv "$stage1" "$file1" || ok=0
  if [ "$ok" = 1 ] && [ -n "$file2" ]; then
    chmod 600 "$stage2" && mv "$stage2" "$file2" || ok=0
  fi
  if [ "$ok" = 1 ]; then
    if sh "$ROOT/resolvguard.sh" validate > "$report" 2>&1; then
      if [ "$file1" = "$SETTINGS" ] || [ "$file2" = "$SETTINGS" ]; then . "$SETTINGS"; fi
      if [ -e "$SCHEDULE_MARKER" ] && [ "$old_interval" != "$SCHEDULE_INTERVAL_MINUTES" ]; then
        _RegisterScheduleCron_ || ok=0
      fi
    else
      cat "$report" >&2
      ok=0
    fi
  fi
  rm -f "$report"
  if [ "$ok" != 1 ]; then
    mv -f "$backup1" "$file1" || _Fail_ "CRITICAL: could not restore $file1"
    if [ -n "$backup2" ]; then mv -f "$backup2" "$file2" || _Fail_ "CRITICAL: could not restore $file2"; fi
    . "$SETTINGS"
    if [ -e "$SCHEDULE_MARKER" ]; then _RegisterScheduleCron_ || :; fi
    rm -f "$stage1" "$stage2"
    _Fail_ 'Configuration rejected; previous values restored'
    return 1
  fi
  rm -f "$backup1" "$backup2" "$stage2"
  _Say_ 'Configuration: SAVED'
  # Keep the WebUI's own configuration feed current for SSH changes as well.
  # This is RAM-only, best-effort, and never changes whether the commit succeeded.
  _RGWebConfig_ snapshot >/dev/null 2>&1 || :
  if [ -e "$AUTO_FAILOVER_MARKER" ]; then
    _Say_ 'DNS policy: REAPPROVAL REQUIRED'
  fi
}

_StageTSVFile_() {
  local file mode kind key value staged
  file="$1"; mode="$2"; kind="$3"; key="$4"; value="$5"; staged="$6"
  awk -F'|' -v op="$mode" -v kind="$kind" -v target="$key" -v replacement="$value" '
    BEGIN {
      OFS="|"
      # An edit can legitimately change a legacy unsupported health RR type.
      # Reject a destination-key collision instead of overwriting another rule.
      split(replacement, rfields, "|")
      replacement_key=(kind=="check" ? rfields[1] "|" rfields[2] : rfields[1])
    }
    {
      k=($0 ~ /^#/ || $0=="" ? "" : (kind=="check" ? $1 "|" $2 : $1))
      if (op=="edit" && k==replacement_key && k!=target) collision++
      if (k==target) {
        found++
        if (op=="edit") print replacement
      } else print $0
    }
    END {
      if (op=="add" && found==0) print replacement
      else if (op=="add" || found!=1 || (op=="edit" && collision!=0)) exit 1
    }
  ' "$file" > "$staged" || { rm -f "$staged"; _Fail_ 'Target missing, already present or duplicated'; return 1; }
}

_ChangeTSVFile_() (
  local file kind mode key value staged
  file="$1"; kind="$2"; mode="$3"; key="$4"; value="${5:-}"
  _AcquireConfigLock_ || { _Fail_ 'Another configuration commit is running'; return 1; }
  trap '_ReleaseConfigLock_ >/dev/null 2>&1 || :' EXIT HUP INT TERM
  _CheckConfigurationSafety_ || return 1
  staged="$file.rg-stage.$$"
  [ ! -e "$staged" ] && [ ! -L "$staged" ] || return 1
  _StageTSVFile_ "$file" "$mode" "$kind" "$key" "$value" "$staged" || return 1
  _CommitConfigurationLocked_ "$file" "$staged"
)


_ValidateSettingValue_() {
  local key value
  key="$1"; value="$2"
  case "$key" in
    SCHEDULE_INTERVAL_MINUTES) case "$value" in 1|2|5|10|15|20|30|60) :;; *) _Fail_ 'Choose 1/2/5/10/15/20/30/60'; return 1;; esac ;;
    FAST_CONFIRM_SECONDS) case "$value" in ''|*[!0-9]*) return 1;; esac
      [ "$value" -ge 0 ] && [ "$value" -le 15 ] || return 1 ;;
    FAIL_THRESHOLD|RECOVERY_THRESHOLD) case "$value" in ''|*[!0-9]*) return 1;; esac
      [ "$value" -ge 1 ] && [ "$value" -le 20 ] || return 1 ;;
    TIMEOUT_SECONDS) case "$value" in 1|2|3|4|5|6|7|8|9|10|11|12|13|14|15) :;; *) return 1;; esac ;;
    BOOT_MIN_UPTIME_SECONDS) case "$value" in ''|*[!0-9]*) return 1;; esac
      [ "$value" -ge 0 ] && [ "$value" -le 3600 ] || return 1 ;;
    SYSLOG_HEALTH_INTERVAL_MINUTES) case "$value" in 0|15|30|60) :;; *) return 1;; esac ;;
    CA_FILE|WAN_STUBBY_CONFIG)
      case "$value" in /*) _IsSafeToken_ "$value" || return 1;; *) _Fail_ 'Enter an absolute path'; return 1;; esac
      [ -r "$value" ] || { _Fail_ 'File does not exist or cannot be read'; return 1; } ;;
    *) _Fail_ 'Unknown setting'; return 1 ;;
  esac
}

_SetSetting_() {
  local key value staged
  key="$1"; value="$2"
  _ValidateSettingValue_ "$key" "$value" || return 1
  (
    _AcquireConfigLock_ || { _Fail_ 'Another configuration commit is running'; return 1; }
    trap '_ReleaseConfigLock_ >/dev/null 2>&1 || :' EXIT HUP INT TERM
    _CheckConfigurationSafety_ || return 1
    staged="$SETTINGS.rg-stage.$$"
    [ ! -e "$staged" ] && [ ! -L "$staged" ] || return 1
    if ! awk -v k="$key" -v v="$value" '
      index($0,k "=")==1 {print k "=" v; seen++; next}
      {print}
      END {if (seen>1) exit 1; if (seen==0) print k "=" v}
    ' "$SETTINGS" > "$staged"; then
      rm -f "$staged"; return 1
    fi
    _CommitConfigurationLocked_ "$SETTINGS" "$staged"
  ) || return 1
  . "$SETTINGS"
}


_PromptSetting_() {
  local key current hint
  key="$1"; current="$2"; hint="$3"
  while :; do
    _Ask_ "$hint" "$current" || return 1
    if _ValidateSettingValue_ "$key" "$RG_ANSWER"; then
      _SetSetting_ "$key" "$RG_ANSWER"
      return $?
    fi
    _Say_ '  Invalid setting. Please try again, or enter e/exit to cancel.'
  done
}

_ShowMonitoringSettingsMenu_() {
  local choice
  while :; do
    _ShowHeader_ 'Monitoring Settings'
    _PrintMenuItem_ si "Schedule interval: ${SCHEDULE_INTERVAL_MINUTES} min"
    _PrintMenuItem_ fc "Fast failure confirmation: ${FAST_CONFIRM_SECONDS}s"
    _PrintMenuItem_ ft "Failure threshold: $FAIL_THRESHOLD"
    _PrintMenuItem_ rt "Recovery threshold: $RECOVERY_THRESHOLD"
    _PrintMenuItem_ qt "DoT query timeout: ${TIMEOUT_SECONDS}s"
    _PrintMenuItem_ sw "Startup warmup: ${BOOT_MIN_UPTIME_SECONDS}s"
    _PrintMenuItem_ sh "Healthy syslog heartbeat: ${SYSLOG_HEALTH_INTERVAL_MINUTES} min (0=off)"
    if [ -r "$SCHEDULE_MARKER" ]; then
      if [ -r "$AUTO_FAILOVER_MARKER" ]; then
        _PrintMenuItem_ rc 'Recurring DNS Monitoring: ON (Toggle; OFF also disables failover)'
      else
        _PrintMenuItem_ rc 'Recurring DNS Monitoring: ON (Toggle)'
      fi
    else
      _PrintMenuItem_ rc 'Recurring DNS Monitoring: OFF (Toggle)'
    fi
    _PrintMenuItem_ e 'Back'
    _PrintMenuFooter_
    IFS= read -r choice || return 0
    choice="$(_NormalizeMenuChoice_ "$choice")"
    printf '\n'
    case "$choice" in
      SI) _PromptSetting_ SCHEDULE_INTERVAL_MINUTES "$SCHEDULE_INTERVAL_MINUTES" 'Interval (1/2/5/10/15/20/30/60)' ; _PromptEnter_ ;;
      FC) _PromptSetting_ FAST_CONFIRM_SECONDS "$FAST_CONFIRM_SECONDS" 'Fast confirmation seconds (0-15)' ; _PromptEnter_ ;;
      FT) _PromptSetting_ FAIL_THRESHOLD "$FAIL_THRESHOLD" 'Failure threshold (1-20)' ; _PromptEnter_ ;;
      RT) _PromptSetting_ RECOVERY_THRESHOLD "$RECOVERY_THRESHOLD" 'Recovery threshold (1-20)' ; _PromptEnter_ ;;
      QT) _PromptSetting_ TIMEOUT_SECONDS "$TIMEOUT_SECONDS" 'DNS query timeout (1-15)' ; _PromptEnter_ ;;
      SW) _PromptSetting_ BOOT_MIN_UPTIME_SECONDS "$BOOT_MIN_UPTIME_SECONDS" 'Boot warmup (0-3600s)' ; _PromptEnter_ ;;
      SH) _PromptSetting_ SYSLOG_HEALTH_INTERVAL_MINUTES "$SYSLOG_HEALTH_INTERVAL_MINUTES" 'Syslog heartbeat minutes (0/15/30/60)' ; _PromptEnter_ ;;
      RC) _ToggleRecurringMonitoring_; _PromptEnter_ ;;
      E|EXIT) return 0 ;;
      *) _ShowInvalidSelection_ ;;
    esac
  done
}

_ShowIntegrationSettingsMenu_() {
  local choice
  while :; do
    _ShowHeader_ 'DNS Integration Settings'
    _PrintMenuItem_ ca "CA certificate bundle: $CA_FILE"
    _PrintMenuItem_ sc "Production Stubby config: $WAN_STUBBY_CONFIG"
    _PrintMenuItem_ e 'Back'
    _PrintMenuFooter_
    IFS= read -r choice || return 0
    choice="$(_NormalizeMenuChoice_ "$choice")"
    printf '\n'
    case "$choice" in
      CA) _PromptSetting_ CA_FILE "$CA_FILE" 'CA bundle path'; _PromptEnter_ ;;
      SC) _PromptSetting_ WAN_STUBBY_CONFIG "$WAN_STUBBY_CONFIG" 'Production Stubby YAML path'; _PromptEnter_ ;;
      E|EXIT) return 0 ;;
      *) _ShowInvalidSelection_ ;;
    esac
  done
}

_IsValidDNSCheck_() {
  _IsValidDomain_ "$1" && _IsSupportedHealthRecordType_ "$2" && _IsValidRCODE_ "$3" &&
    _IsValidDNSAnswerCount_ "$4" && _IsSafeToken_ "$5"
}

_PromptDNSCheck_() {
  local qname qtype rcode count rdata
  _AskValidated_ 'DNS hostname' "${1:-}" _IsValidDomain_ || return 1; qname="$RG_ANSWER"
  _AskValidated_ 'DNS record type (e.g. A/AAAA/CNAME/MX/TXT)' "${2:-A}" _IsSupportedHealthRecordType_ upper || return 1; qtype="$RG_ANSWER"
  _AskValidated_ 'Expected RCODE' "${3:-NOERROR}" _IsValidRCODE_ upper || return 1; rcode="$RG_ANSWER"
  _AskValidated_ 'Expected answer count (ANY, AT_LEAST_1, or exact number)' "${4:-ANY}" _IsValidDNSAnswerCount_ upper || return 1; count="$RG_ANSWER"
  _AskValidated_ 'Expected record data (- to ignore)' "${5:--}" _IsSafeToken_ || return 1; rdata="$RG_ANSWER"
  _IsValidDNSCheck_ "$qname" "$qtype" "$rcode" "$count" "$rdata" || {
    _Fail_ 'Invalid DNS check fields'; return 1;
  }
  RG_CHECK_ROW="$qname|$qtype|$rcode|$count|$rdata"
}


_ShowDNSHealthChecksMenu_() {
  local choice host type oldrow oldkey _rg_c _rg_n _rg_v
  while :; do
    _ShowHeader_ 'DNS Health Checks'
    _Say_ '  Hostname | Type | RCODE | Count | Expected data'
    awk -F'|' '$1 !~ /^#/ && NF==5 {printf "  %s | %s | %s | %s | %s\n",$1,$2,$3,$4,$5}' "$CHECKS"
    _PrintMenuItem_ ad 'Add DNS health check'
    _PrintMenuItem_ ch 'Change existing health check'
    _PrintMenuItem_ de 'Delete health check'
    _PrintMenuItem_ e 'Back'
    _PrintMenuFooter_
    IFS= read -r choice || return 0
    choice="$(_NormalizeMenuChoice_ "$choice")"; printf '\n'
    case "$choice" in
      AD)
        _PromptDNSCheck_ || { _PromptEnter_; continue; }
        oldkey="$(printf '%s\n' "$RG_CHECK_ROW" | cut -d'|' -f1-2)"
        _ChangeTSVFile_ "$CHECKS" check add "$oldkey" "$RG_CHECK_ROW"; _PromptEnter_ ;;
      CH|DE)
        _AskValidated_ 'Existing hostname' '' _IsValidDomain_ || continue; host="$RG_ANSWER"
        # Lookup must still accept an old invalid type so it can be repaired.
        _AskValidated_ 'Existing record type' A _IsValidRecordType_ upper || continue; type="$RG_ANSWER"
        oldkey="$host|$type"
        oldrow="$(awk -F'|' -v h="$host" -v t="$type" '$1==h && $2==t {print;exit}' "$CHECKS")"
        [ -n "$oldrow" ] || { _Fail_ 'DNS health check not found'; _PromptEnter_; continue; }
        if [ "$choice" = DE ]; then
          _ConfirmYesNo_ "Delete DNS check $oldkey?" && _ChangeTSVFile_ "$CHECKS" check del "$oldkey"
        else
          IFS='|' read -r host type _rg_c _rg_n _rg_v <<EOF_RG_CHECK
$oldrow
EOF_RG_CHECK
          _PromptDNSCheck_ "$host" "$type" "$_rg_c" "$_rg_n" "$_rg_v" &&
            _ChangeTSVFile_ "$CHECKS" check edit "$oldkey" "$RG_CHECK_ROW"
        fi
        _PromptEnter_ ;;
      E|EXIT) return 0 ;;
      *) _ShowInvalidSelection_ ;;
    esac
  done
}

# Shared backup preset catalog: Quick Setup and Advanced Add use identical
# upstream IPs, Strict DoT identities, and provider abbreviations.
_PrintBackupPresetChoices_() {
  printf '  %sgo.%s %-20s %s\n' "$RG_GREEN" "$RG_RESET" Google '8.8.8.8, 8.8.4.4'
  printf '  %scs.%s %-20s %s\n' "$RG_GREEN" "$RG_RESET" 'Cloudflare Security' '1.1.1.2, 1.0.0.2'
  printf '  %sqs.%s %-20s %s\n' "$RG_GREEN" "$RG_RESET" 'Quad9 Security' '9.9.9.9, 149.112.112.112'
  printf '  %scd.%s Custom DoT resolvers (guided configuration)\n' "$RG_GREEN" "$RG_RESET"
}

_SetBackupPreset_() {
  RG_PRESET_NAME=''; RG_PRESET_IP1=''; RG_PRESET_IP2=''; RG_PRESET_HOST=''; RG_PRESET_IDPREFIX=''
  case "$1" in
    GO) RG_PRESET_NAME=Google; RG_PRESET_IP1=8.8.8.8; RG_PRESET_IP2=8.8.4.4; RG_PRESET_HOST=dns.google; RG_PRESET_IDPREFIX=google ;;
    CS) RG_PRESET_NAME='Cloudflare Security'; RG_PRESET_IP1=1.1.1.2; RG_PRESET_IP2=1.0.0.2; RG_PRESET_HOST=security.cloudflare-dns.com; RG_PRESET_IDPREFIX=cloudflare ;;
    QS) RG_PRESET_NAME='Quad9 Security'; RG_PRESET_IP1=9.9.9.9; RG_PRESET_IP2=149.112.112.112; RG_PRESET_HOST=dns.quad9.net; RG_PRESET_IDPREFIX=quad9 ;;
    *) return 1 ;;
  esac
}

_ChooseBackupAddMode_() {
  local selection
  while :; do
    _ShowHeader_ 'Add Backup DoT Resolvers'
    _Say_ 'Select a preset pair, or add one custom resolver.'
    _PrintBackupPresetChoices_
    printf '  %se.%s  Cancel / Back\n' "$RG_GREEN" "$RG_RESET"
    _PrintMenuFooter_
    IFS= read -r selection || return 1
    selection="$(_NormalizeMenuChoice_ "$selection")"
    printf '\n'
    case "$selection" in
      GO|CS|QS|CD) RG_BACKUP_ADD_CHOICE="$selection"; return 0 ;;
      E|EXIT) return 1 ;;
      *) _ShowInvalidSelection_ ;;
    esac
  done
}

# The preset is committed as ONE validated configuration transaction: either
# both endpoints are saved, or the pre-existing backup file is restored.
_InstallBackupPreset_() (
  local choice id1 id2 staged
  choice="$1"
  _SetBackupPreset_ "$choice" || return 1
  id1="${RG_PRESET_IDPREFIX}1"
  id2="${RG_PRESET_IDPREFIX}2"
  _AcquireConfigLock_ || { _Fail_ 'Another configuration commit is running'; return 1; }
  trap '_ReleaseConfigLock_ >/dev/null 2>&1 || :' EXIT HUP INT TERM
  _CheckConfigurationSafety_ || return 1
  _PrepareProviders_ || return 1
  if awk -F'|' -v h="$RG_PRESET_HOST" -v port=853 -v a="$RG_PRESET_IP1" -v b="$RG_PRESET_IP2" \
    '$1 ~ /^wan[0-9]+$/ && (($3==h && $4==port) || $2==a || $2==b) {found=1} END {exit !found}' "$PROVIDERS"; then
    _Fail_ 'This provider is already enrolled in preferred WAN DNS; choose a different independent backup'
    return 1
  fi
  if awk -F'|' -v h="$RG_PRESET_HOST" -v port=853 -v a="$RG_PRESET_IP1" -v b="$RG_PRESET_IP2" -v one="$id1" -v two="$id2" '
    $1 !~ /^#/ && $1 != "" && ($1==one || $1==two || ($3==h && $4==port) || $2==a || $2==b) {found=1}
    END {exit !found}' "$EXTRA_PROVIDERS"; then
    _Fail_ 'Preset already configured, partially present, or IDs conflict; review existing backup entries first'
    return 1
  fi
  staged="$EXTRA_PROVIDERS.rg-stage.$$"
  [ ! -e "$staged" ] && [ ! -L "$staged" ] || return 1
  cp "$EXTRA_PROVIDERS" "$staged" || return 1
  if ! printf '%s|%s|%s|853\n%s|%s|%s|853\n' \
    "$id1" "$RG_PRESET_IP1" "$RG_PRESET_HOST" \
    "$id2" "$RG_PRESET_IP2" "$RG_PRESET_HOST" >> "$staged"; then
    rm -f "$staged"; return 1
  fi
  _CommitConfigurationLocked_ "$EXTRA_PROVIDERS" "$staged" || return 1
  _Say_ "Backup DNS: ADDED ($RG_PRESET_NAME; $id1, $id2)"
  _Say_ 'DNS policy: REAPPROVAL REQUIRED'
)

_AskBackupField_() {
  local validator
  validator="${3:-}"
  if [ -n "$validator" ]; then
    _AskValidated_ "$1" "${2:-}" "$validator"
  else
    _Ask_ "$1" "${2:-}"
  fi
}

_ShowBackupResolversMenu_() {
  local choice id ip tls tport oldrow
  while :; do
    _ShowHeader_ 'Backup DoT Resolvers'
    _Say_ '  ID | IPv4/IPv6 | TLS authentication hostname | TLS port'
    awk -F'|' '$1 !~ /^#/ && NF==4 {printf "  %s | %s | %s | %s\n",$1,$2,$3,$4}' "$EXTRA_PROVIDERS"
    _PrintMenuItem_ ad 'Add backup resolver (presets or custom)'
    _PrintMenuItem_ ch 'Change backup resolver'
    _PrintMenuItem_ de 'Delete backup resolver'
    _PrintMenuItem_ e 'Back'
    _PrintMenuFooter_
    IFS= read -r choice || return 0
    choice="$(_NormalizeMenuChoice_ "$choice")"; printf '\n'
    case "$choice" in
      AD|CH)
        # Advise before collecting input; commits repeat this check under the
        # WAN lock so scheduled failover cannot race a configuration write.
        _CheckConfigurationSafety_ || { _PromptEnter_; continue; }
        if [ "$choice" = AD ]; then
          _ChooseBackupAddMode_ || continue
          if [ "$RG_BACKUP_ADD_CHOICE" != CD ]; then
            _SetBackupPreset_ "$RG_BACKUP_ADD_CHOICE" || continue
            _Say_ "Selected: $RG_PRESET_NAME ($RG_PRESET_IP1, $RG_PRESET_IP2)"
            _ConfirmYesNo_ 'Add both backup endpoints?' || continue
            _InstallBackupPreset_ "$RG_BACKUP_ADD_CHOICE"
            _PromptEnter_
            continue
          fi
        fi
        if [ "$choice" = CH ]; then
          _AskBackupField_ 'Existing resolver ID' '' _IsValidBackupProviderID_ || continue; id="$RG_ANSWER"
          oldrow="$(awk -F'|' -v z="$id" '$1==z {print;exit}' "$EXTRA_PROVIDERS")"
          [ -n "$oldrow" ] || { _Fail_ 'Resolver not found'; _PromptEnter_; continue; }
          IFS='|' read -r id ip tls tport <<EOF_RG_PROVIDER
$oldrow
EOF_RG_PROVIDER
        else
          _AskBackupField_ 'New resolver ID' '' _IsValidBackupProviderID_ || continue; id="$RG_ANSWER"
          ip=''; tls=''; tport='853'
        fi
        _Say_ 'Enter e or exit at any prompt to cancel.'
        _AskBackupField_ 'Resolver IPv4/IPv6' "$ip" _IsValidIP_ || continue; ip="$RG_ANSWER"
        _AskBackupField_ 'Certificate TLS authentication hostname' "$tls" _IsValidDomain_ || continue; tls="$RG_ANSWER"
        _AskBackupField_ 'Upstream TLS port' "${tport:-853}" _IsValidTLSPort_ || continue; tport="$RG_ANSWER"
        if ! _IsValidID_ "$id" || ! _IsValidIP_ "$ip" || ! _IsValidDomain_ "$tls" || ! _IsValidTLSPort_ "$tport"; then
          _Fail_ 'Invalid provider ID, IPv4/IPv6, TLS name or port'; _PromptEnter_; continue
        fi
        case "$id" in wan[0-9]*) _Fail_ 'Resolver IDs beginning wan + number are reserved'; _PromptEnter_; continue;; esac
        if [ "$choice" = AD ]; then
          _ChangeTSVFile_ "$EXTRA_PROVIDERS" provider add "$id" "$id|$ip|$tls|$tport"
        else
          _ChangeTSVFile_ "$EXTRA_PROVIDERS" provider edit "$id" "$id|$ip|$tls|$tport"
        fi
        _PromptEnter_ ;;
      DE)
        _CheckConfigurationSafety_ || { _PromptEnter_; continue; }
        _AskBackupField_ 'Resolver ID to delete' '' _IsValidBackupProviderID_ || continue; id="$RG_ANSWER"
        _ConfirmYesNo_ "Delete backup resolver $id?" && _ChangeTSVFile_ "$EXTRA_PROVIDERS" provider del "$id"
        _PromptEnter_ ;;
      E|EXIT) return 0 ;;
      *) _ShowInvalidSelection_ ;;
    esac
  done
}

_ShowConfigurationMenu_() {
  local choice
  while :; do
    _ShowHeader_ 'Configuration'
    _PrintMenuItem_ ms 'Monitoring Settings'
    _PrintMenuItem_ is 'Integration Settings'
    _PrintMenuItem_ hc 'Health Checks'
    _PrintMenuItem_ br 'Backup DoT Resolvers'
    _PrintMenuItem_ e 'Back'
    _PrintMenuFooter_
    IFS= read -r choice || return 0
    choice="$(_NormalizeMenuChoice_ "$choice")"
    printf '\n'
    case "$choice" in
      MS) _ShowMonitoringSettingsMenu_ ;;
      IS) _ShowIntegrationSettingsMenu_ ;;
      HC) _ShowDNSHealthChecksMenu_ ;;
      BR) _ShowBackupResolversMenu_ ;;
      E|EXIT) return 0 ;;
      *) _ShowInvalidSelection_ ;;
    esac
  done
}


# Online update: GitHub-hosted version.txt and version-pinned single-script Release asset.
# An update replaces the installed script and removes its temporary rollback
# files. Router NVRAM, DNS policy, enrollment, and transaction state are not
# modified by the update process.
_FetchHTTPS_() {
  local url dest
  url="$1"; dest="$2"
  case "$url" in https://*) : ;; *) _Fail_ 'HTTPS URL required'; return 1 ;; esac
  # Deliberately require curl. HTTPS-only redirects and CA verification must not
  # silently degrade to a downloader with weaker transport validation.
  if curl -fsSL --retry 2 --retry-delay 1 --connect-timeout 10 --max-time 60 \
      --proto '=https' --proto-redir '=https' -o "$dest" "$url" 2>/dev/null &&
      [ -s "$dest" ] && [ ! -L "$dest" ]; then
    return 0
  fi
  rm -f "$dest"
  _Fail_ 'Authenticated HTTPS download failed'
  return 1
}

_IsValidVersion_() { printf '%s\n' "$1" | LC_ALL=C grep -Eq '^[0-9]+([.][0-9]+){1,3}$'; }
_IsNewerVersion_() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    n=split(a,x,"."); m=split(b,y,"."); k=(n>m?n:m)
    for(i=1;i<=k;i++) {u=x[i]+0; v=y[i]+0; if(u>v)exit 0; if(u<v)exit 1}
    exit 1
  }'
}

# Development's version.txt stays a single line. Read the build tag from
# the development script itself instead of adding a second manifest field.
_ReadDevBuildTag_() {
  local candidate buildtag dev_script_url
  dev_script_url="${1:-$UPDATE_DEV_SCRIPT_URL}"
  candidate="$RUNTIME/dev-script-check.$$"
  [ ! -e "$candidate" ] && [ ! -L "$candidate" ] || {
    _Fail_ 'Development script staging path already exists'; return 1;
  }
  if ! _FetchHTTPS_ "$dev_script_url" "$candidate"; then
    rm -f "$candidate"; return 1
  fi
  if [ "$(wc -c < "$candidate")" -gt 1048576 ] || ! sh -n "$candidate" ||
      ! grep -Fx "readonly SCRIPT_VERSION=$RELEASE_VERSION" "$candidate" >/dev/null 2>&1 ||
      ! grep -Fx "readonly SCRIPT_NAME=\"$SCRIPT_NAME\"" "$candidate" >/dev/null 2>&1 ||
      ! grep -Fx 'SCRIPT_BRANCH="dev"' "$candidate" >/dev/null 2>&1 ||
      ! grep -Fx "CONFIG_SCHEMA=$CONFIG_SCHEMA" "$candidate" >/dev/null 2>&1 ||
      ! grep -F 'amtmupdate)' "$candidate" >/dev/null 2>&1; then
    rm -f "$candidate"
    _Fail_ 'Development source failed version, channel, schema or syntax validation'
    return 1
  fi
  buildtag="$(sed -n 's/^readonly SCRIPT_VERSTAG="\([0-9][0-9]*\)"$/\1/p' "$candidate")"
  rm -f "$candidate" || return 1
  if ! printf '%s\n' "$buildtag" | LC_ALL=C grep -Eq '^[0-9]{8,14}$'; then
    _Fail_ 'Invalid or missing development build tag'; return 1
  fi
  RELEASE_VERSTAG="$buildtag"
  return 0
}

_IsNewerBuildTag_() {
  # Numeric comparison via awk works for 8-14 digit tags on 32-bit ash.
  awk -v remote="$1" -v localtag="$2" 'BEGIN { exit !(remote+0 > localtag+0) }'
}

_ReadReleaseManifest_() {
  local manifest records requested_channel requested_manifest_url requested_dev_url
  requested_channel="${1:-$UPDATE_CHANNEL}"
  case "$requested_channel" in
    development)
      requested_manifest_url="$SCRIPT_URL_BASE/refs/heads/dev/version.txt"
      requested_dev_url="$SCRIPT_URL_BASE/refs/heads/dev/resolvguard.sh"
      ;;
    stable)
      requested_manifest_url="$SCRIPT_URL_BASE/refs/heads/main/version.txt"
      requested_dev_url=''
      ;;
    *)
      _Fail_ "Unsupported update channel: $requested_channel"
      return 1
      ;;
  esac
  manifest="$RUNTIME/release-version.$$"
  [ ! -e "$manifest" ] && [ ! -L "$manifest" ] || {
    _Fail_ 'Update version staging path already exists'; return 1;
  }
  if ! _FetchHTTPS_ "$requested_manifest_url" "$manifest"; then
    rm -f "$manifest"; return 1
  fi
  records="$(awk 'END { print NR }' "$manifest")"
  if [ "$records" != 1 ] || [ "$(wc -c < "$manifest")" -gt 64 ]; then
    rm -f "$manifest"; _Fail_ 'Invalid version.txt (expected exactly one version line)'; return 1
  fi
  RELEASE_VERSION="$(sed -n '1p' "$manifest")"
  rm -f "$manifest" || return 1
  _IsValidVersion_ "$RELEASE_VERSION" || { _Fail_ 'Invalid remote version'; return 1; }
  # Channel and asset URL are locally pinned: version.txt cannot redirect
  # downloads to an arbitrary host or asset name.
  RELEASE_VERSTAG=''
  RELEASE_CHANNEL="$requested_channel"
  if [ "$requested_channel" = development ]; then
    RELEASE_SCRIPT_URL="$requested_dev_url"
    _ReadDevBuildTag_ "$requested_dev_url" || return 1
  else
    RELEASE_SCRIPT_URL="$RELEASE_URL_BASE/v$RELEASE_VERSION/$RELEASE_UPDATE_ASSET"
  fi
  return 0
}

_UpdateSafetyPreflight_() {
  _RequireGatewayRole_ || return 1
  _IsInstallationComplete_ || {
    _Fail_ 'ResolvGuard installation has not completed'; return 1;
  }
  [ "$ROOT" = "$INSTALL_ROOT" ] || {
    _Fail_ 'Updates are restricted to the installed add-on directory'; return 1;
  }
  [ -f "$ROOT/resolvguard.sh" ] && [ ! -L "$ROOT/resolvguard.sh" ] || {
    _Fail_ 'Installed script is missing or a symbolic link'; return 1;
  }
  [ -d "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ] || {
    _Fail_ 'State directory missing or unsafe'; return 1;
  }
  for path in "$PENDING_TRANSACTION" "$RECOVERY_HOLD" "$PREFERRED_SYNC" \
              "$ACTIVE_POOL" "$ACTIVE_RULELIST"; do
    if [ -e "$path" ] || [ -L "$path" ]; then
      _Fail_ "Managed WAN/recovery state prevents updating: $path"
      return 1
    fi
  done
  return 0
}

# Used by restore, update and uninstall after acquiring the WAN lock. The config
# lock may be absent if its later acquisition failed; do not release it then.
_CleanupMaintenanceLocks_() {
  if [ "${RG_CONFIG_LOCK_ALREADY_HELD:-0}" = 1 ]; then
    _ReleaseConfigLock_ >/dev/null 2>&1 || :
    RG_CONFIG_LOCK_ALREADY_HELD=0
  fi

  _ReleaseWANLock_ >/dev/null 2>&1 || :
  _ReleaseMaintenancePriority_ >/dev/null 2>&1 || :
}

_ApplyVerifiedUpdate_() (
  local stage newscript staged installed backup tempbackup
  umask 077
  _UpdateSafetyPreflight_ || exit 1
  if ! _AcquireWANLockForMaintenance_; then
    _Fail_ 'Unable to reserve WAN access for update'
    exit 1
  fi
  # Protect against cron/manual operations and synchronize the short script
  # replacement with interactive configuration commits.
  trap '_CleanupMaintenanceLocks_' EXIT
  trap 'exit 130' INT
  trap 'exit 143' HUP TERM
  _UpdateSafetyPreflight_ || exit 1
  stage="$RUNTIME/update-$$"
  [ ! -e "$stage" ] && [ ! -L "$stage" ] && mkdir "$stage" || {
    _Fail_ 'Unsafe update staging directory'; exit 1;
  }
  # Production uses a version-pinned .sh Release asset; development uses
  # the raw dev .sh script. Neither path downloads configuration files.
  newscript="$stage/$RELEASE_UPDATE_ASSET"
  if ! _FetchHTTPS_ "$RELEASE_SCRIPT_URL" "$newscript"; then
    rm -rf "$stage"; exit 1
  fi
  [ "$(wc -c < "$newscript")" -le 1048576 ] || {
    rm -rf "$stage"; _Fail_ 'Update script exceeds size limit'; exit 1;
  }
  sh -n "$newscript" || {
    rm -rf "$stage"; _Fail_ 'Downloaded script failed shell syntax validation'; exit 1;
  }
  grep -Fx "readonly SCRIPT_VERSION=$RELEASE_VERSION" "$newscript" >/dev/null 2>&1 &&
    grep -Fx "readonly SCRIPT_NAME=\"$SCRIPT_NAME\"" "$newscript" >/dev/null 2>&1 &&
    grep -Fx "CONFIG_SCHEMA=$CONFIG_SCHEMA" "$newscript" >/dev/null 2>&1 &&
    grep -F 'amtmupdate)' "$newscript" >/dev/null 2>&1 || {
    rm -rf "$stage"; _Fail_ 'Incompatible script name, version, schema or updater interface'; exit 1;
  }
  if [ "$RELEASE_CHANNEL" = development ]; then
    grep -Fx 'SCRIPT_BRANCH="dev"' "$newscript" >/dev/null 2>&1 &&
      grep -Fx "readonly SCRIPT_VERSTAG=\"$RELEASE_VERSTAG\"" "$newscript" >/dev/null 2>&1 || {
      rm -rf "$stage"; _Fail_ 'Development update branch or build tag mismatch'; exit 1;
    }
  else
    grep -Fx 'SCRIPT_BRANCH="master"' "$newscript" >/dev/null 2>&1 || {
      rm -rf "$stage"; _Fail_ 'Release asset is not marked as stable'; exit 1;
    }
  fi
  # Always download and verify the current ASP whenever the target script
  # declares WebUI support. Older releases without it may still be selected.
  update_webui=0
  if grep -Fx '# RESOLVGUARD WEBUI ASSET ResolvGuard.asp' "$newscript" >/dev/null 2>&1; then
    update_webui=1
    newasp="$stage/ResolvGuard.asp"
    asp_url="$(_WebUIAssetURL_ "$RELEASE_CHANNEL" "$RELEASE_VERSION")" || exit 1
    _FetchHTTPS_ "$asp_url" "$newasp" || { rm -rf "$stage";exit 1; }
    _VerifyWebUIAsset_ "$newasp" "$RELEASE_VERSION" "$RELEASE_VERSTAG" "$RELEASE_CHANNEL" || {
      rm -rf "$stage";_Fail_ 'WebUI asset identity/content invalid; update left untouched';exit 1;
    }
  fi
  _AcquireConfigLock_ || {
    rm -rf "$stage"
    _Fail_ 'Configuration commit in progress; script replacement deferred'
    exit 1
  }
  RG_CONFIG_LOCK_ALREADY_HELD=1
  _UpdateSafetyPreflight_ || exit 1
  installed="$ROOT/resolvguard.sh"
  staged="$ROOT/.resolvguard.sh.update.$$"
  tempbackup="$STATE_DIR/.updater-previous.sh.$$"
  backup="$STATE_DIR/updater-previous.sh"
  asp_target="$ROOT/ResolvGuard.asp"
  asp_staged="$ROOT/.ResolvGuard.asp.update.$$"
  asp_tempbackup="$STATE_DIR/.updater-previous.asp.$$"
  asp_had_old=0
  asp_published=0
  script_published=0

  # Both replacements are staged on the same JFFS filesystem. Preserve the
  # installed versions only until both new files verify; no lasting backup.
  for path in "$staged" "$tempbackup" "$asp_staged" "$asp_tempbackup"; do
    if [ -e "$path" ] || [ -L "$path" ]; then
      rm -rf "$stage"
      _Fail_ 'Update staging or temporary rollback path occupied'
      exit 1
    fi
  done
  if [ -L "$backup" ] || { [ -e "$backup" ] && [ ! -f "$backup" ]; }; then
    rm -rf "$stage";_Fail_ 'Unsafe legacy updater script backup';exit 1
  fi
  if [ -e "$asp_target" ] || [ -L "$asp_target" ]; then
    [ -f "$asp_target" ] && [ ! -L "$asp_target" ] || {
      rm -rf "$stage";_Fail_ 'Unsafe installed WebUI ASP';exit 1;
    }
    asp_had_old=1
  fi
  if ! cp "$newscript" "$staged" || ! chmod 755 "$staged" ||
     ! cp "$installed" "$tempbackup" || ! chmod 600 "$tempbackup"; then
    rm -f "$staged" "$tempbackup"
    rm -rf "$stage"
    _Fail_ 'Cannot stage new script and temporary rollback copy'
    exit 1
  fi
  if [ "$update_webui" = 1 ]; then
    if ! cp "$newasp" "$asp_staged" || ! chmod 644 "$asp_staged"; then
      rm -f "$staged" "$tempbackup" "$asp_staged"
      rm -rf "$stage";_Fail_ 'Cannot stage WebUI ASP';exit 1
    fi
    if [ "$asp_had_old" = 1 ] &&
       { ! cp "$asp_target" "$asp_tempbackup" || ! chmod 600 "$asp_tempbackup"; }; then
      rm -f "$staged" "$tempbackup" "$asp_staged" "$asp_tempbackup"
      rm -rf "$stage";_Fail_ 'Cannot preserve previous WebUI ASP';exit 1
    fi
  fi

  rollback_update() {
    rollback_ok=1
    if [ "$script_published" = 1 ]; then
      if ! cp "$tempbackup" "$staged" || ! chmod 755 "$staged" ||
         ! mv -f "$staged" "$installed" || ! cmp -s "$installed" "$tempbackup"; then
        rollback_ok=0
      fi
    fi
    if [ "$asp_published" = 1 ]; then
      if [ "$asp_had_old" = 1 ]; then
        if ! cp "$asp_tempbackup" "$asp_staged" || ! chmod 644 "$asp_staged" ||
           ! mv -f "$asp_staged" "$asp_target" || ! cmp -s "$asp_target" "$asp_tempbackup"; then
          rollback_ok=0
        fi
      elif ! rm -f "$asp_target"; then
        rollback_ok=0
      fi
    fi
    if [ "$rollback_ok" = 1 ]; then
      rm -f "$staged" "$asp_staged" "$tempbackup" "$asp_tempbackup"
      rm -rf "$stage"
      _Fail_ 'Update failed; previous script and ASP restored (where applicable)'
    else
      _Fail_ "CRITICAL: update rollback incomplete; preserved copies at $tempbackup and $asp_tempbackup"
      _Fail_ 'Inspect the installed script/ASP before retrying; DNS state was not modified'
    fi
  }

  if [ "$update_webui" = 1 ]; then
    if ! mv -f "$asp_staged" "$asp_target"; then
      rollback_update
      exit 1
    fi
    asp_published=1
    if ! cmp -s "$asp_target" "$newasp" ||
       ! _VerifyWebUIAsset_ "$asp_target" "$RELEASE_VERSION" "$RELEASE_VERSTAG" "$RELEASE_CHANNEL"; then
      rollback_update
      exit 1
    fi
  fi
  if ! mv -f "$staged" "$installed"; then
    rollback_update
    exit 1
  fi
  script_published=1
  if ! cmp -s "$installed" "$newscript" || ! sh -n "$installed"; then
    rollback_update
    exit 1
  fi

  if ! rm -f "$tempbackup" "$asp_tempbackup"; then
    rm -rf "$stage"
    _Fail_ 'Update verified but temporary rollback cleanup failed; inspect state directory'
    exit 1
  fi
  if [ -f "$backup" ] && ! rm -f "$backup"; then
    rm -rf "$stage";_Fail_ 'Update verified but legacy backup cleanup failed';exit 1
  fi
  if ! rm -rf "$stage"; then
    _Fail_ 'Update verified but download staging cleanup failed';exit 1
  fi

  # Remount to pick up the newly installed root ASP on the native WAN page.
  # Firmware UI may not be ready; a failure is reported rather than risking
  # a DNS-affecting rollback for a purely visual mount operation.
  if [ "$update_webui" = 1 ]; then
    if /bin/sh "$installed" webui bootstrap >/tmp/resolvguard-webui-update-mount.log 2>&1; then
      # Remove old prototype assets only after a successful remount.
      legacy="$ROOT/webui"
      if [ -d "$legacy" ] && [ ! -L "$legacy" ]; then
        for old in ResolvGuard.asp dashboard.htm; do
          if [ -f "$legacy/$old" ] && [ ! -L "$legacy/$old" ]; then
            rm -f "$legacy/$old" || _Say_ "NOTICE: legacy file remains: $legacy/$old"
          fi
        done
        rmdir "$legacy" 2>/dev/null || :
      fi
    else
      _Say_ 'NOTICE: WebUI ASP installed; automatic bootstrap deferred. Run: sh /jffs/addons/ResolvGuard.d/resolvguard.sh webui bootstrap'
      _Say_ 'NOTICE: legacy WebUI files retained until the new page mounts successfully.'
    fi
  fi

  if [ "$RELEASE_CHANNEL" = development ]; then
    _Say_ "ResolvGuard development update: ${SCRIPT_VERSION}_${SCRIPT_VERSTAG} -> ${RELEASE_VERSION}_${RELEASE_VERSTAG}"
  else
    _Say_ "ResolvGuard updated: $SCRIPT_VERSION -> $RELEASE_VERSION"
  fi
  _Say_ 'Update installed and verified successfully.'
  _Say_ 'Temporary update files cleaned up.'
  exit 0
)

# MerlinAU-style CLI: "develop" installs the newest development script;
# "stable" installs the current stable Release asset (even if that is an
# older version). The installed script's SCRIPT_BRANCH marker persists the
# selected channel; subsequent amtmupdate operations follow that channel.
# The normal verified updater lock/rollback path is reused for both commands.
_SwitchReleaseChannel_() {
  local target_channel

  case "${1:-}" in
    develop)
      target_channel=development
      ;;
    stable)
      target_channel=stable
      ;;
    *)
      _Fail_ 'Usage: resolvguard [develop|stable]'
      return 1
      ;;
  esac

  if ! _UpdateSafetyPreflight_; then
    return 1
  fi

  if [ "$UPDATE_CHANNEL" = "$target_channel" ]; then
    _Say_ "Already using the $target_channel channel; checking for updates."
    _ManageOnlineUpdate_ update
    return $?
  fi

  if ! _ReadReleaseManifest_ "$target_channel"; then
    return 1
  fi

  # A development build may have a higher version than published stable.
  # An explicit channel change must never silently downgrade it.
  if _IsNewerVersion_ "$SCRIPT_VERSION" "$RELEASE_VERSION"; then
    _Say_ "NOTICE: $target_channel currently offers v$RELEASE_VERSION, older than installed v$SCRIPT_VERSION."

    if ! _ConfirmYesNo_ 'Install the older release to switch channels?'; then
      _Say_ 'Channel switch cancelled; installed script unchanged.'
      return 1
    fi
  fi

  _Say_ "Switching ResolvGuard from $UPDATE_CHANNEL to $target_channel."
  _ApplyVerifiedUpdate_
}

_ManageOnlineUpdate_() {
  local mode
  mode="${1:-update}"
  case "$mode" in
    check)
      # amtm compatibility probe: no network, no WAN changes or disk writes.
      [ "$ROOT" = "$INSTALL_ROOT" ] && [ -f "$ROOT/resolvguard.sh" ] &&
        [ -n "$UPDATE_MANIFEST_URL" ] && [ -n "$RELEASE_URL_BASE" ] || return 1
      return 0
      ;;
    status|update) : ;;
    *) _Fail_ 'Usage: amtmupdate [check|status|update]'; return 1 ;;
  esac
  _IsInstallationComplete_ || { _Fail_ 'Complete ResolvGuard installation before checking for updates'; return 1; }
  UPDATE_AVAILABLE=0
  [ "$ROOT" = "$INSTALL_ROOT" ] || { _Fail_ 'Update status only supported from installed location'; return 1; }
  _ReadReleaseManifest_ || return 1
  if _IsNewerVersion_ "$RELEASE_VERSION" "$SCRIPT_VERSION"; then
    UPDATE_AVAILABLE=1
  elif [ "$UPDATE_CHANNEL" = development ] &&
       [ "$RELEASE_VERSION" = "$SCRIPT_VERSION" ] &&
       _IsNewerBuildTag_ "$RELEASE_VERSTAG" "$SCRIPT_VERSTAG"; then
    UPDATE_AVAILABLE=1
  fi
  if [ "$UPDATE_AVAILABLE" != 1 ]; then
    _Say_ "ResolvGuard $SCRIPT_VERSION: UP TO DATE ($UPDATE_CHANNEL)"
    return 0
  fi
  if [ "$UPDATE_CHANNEL" = development ]; then
    _Say_ "$SCRIPT_NAME development update available: ${SCRIPT_VERSION}_${SCRIPT_VERSTAG} -> ${RELEASE_VERSION}_${RELEASE_VERSTAG}"
  else
    _Say_ "$SCRIPT_NAME stable update available: $SCRIPT_VERSION -> $RELEASE_VERSION"
  fi
  [ "$mode" = update ] || return 0
  _ApplyVerifiedUpdate_
}

_RemoveOwnedHooks_() {
  local launcher
  _RemoveScheduleHook_ || return 1
  cru d "$SCHEDULE_JOB" >/dev/null 2>&1 || :
  launcher="$LAUNCH_DIR/resolvguard"
  if [ -f "$launcher" ] && [ ! -L "$launcher" ] &&
     grep -Fx '# ResolvGuard-owned launcher' "$launcher" >/dev/null 2>&1 &&
     grep -Fx "exec /bin/sh $ROOT/resolvguard.sh \"\$@\"" "$launcher" >/dev/null 2>&1; then
    rm -f "$launcher" || return 1
  fi
}

# Uninstall succeeds only after the enrolled WAN DNS and running Stubby verify.
_VerifyPreferredDNSForUninstall_() {
  [ -s "$PREF_RULELIST" ] && [ ! -L "$PREF_RULELIST" ] &&
    [ -s "$PREF_PROVIDERS" ] && [ ! -L "$PREF_PROVIDERS" ] || {
      _Fail_ 'Enrolled preferred DNS snapshot missing or unsafe; uninstall blocked'
      return 1
    }
  [ "$(_ReadNVRAM_ dnspriv_enable)" = 1 ] &&
    [ "$(_ReadNVRAM_ dnspriv_profile)" = 1 ] || {
      _Fail_ 'DNS Privacy is not enabled in Strict mode; uninstall blocked'
      return 1
    }
  [ "$(_ReadWANRulelist_)" = "$(cat "$PREF_RULELIST")" ] || {
    _Fail_ 'Preferred WAN DNS rulelist is not active; uninstall blocked'
    return 1
  }
  [ ! -e "$PENDING_TRANSACTION" ] && [ ! -L "$PENDING_TRANSACTION" ] &&
    [ ! -e "$ACTIVE_POOL" ] && [ ! -L "$ACTIVE_POOL" ] &&
    [ ! -e "$ACTIVE_RULELIST" ] && [ ! -L "$ACTIVE_RULELIST" ] &&
    [ ! -e "$RECOVERY_HOLD" ] && [ ! -L "$RECOVERY_HOLD" ] || {
      _Fail_ 'Managed WAN transaction or recovery state remains; uninstall blocked'
      return 1
    }
  # With the enrolled preferred WAN rulelist already active and NO managed
  # transaction or backup ownership, uninstall does not modify WAN DNS.
  # Require actual Strict DoT/Stubby identity and a live Stubby process, but do
  # NOT run the six-attempt DNSMasq forwarding/recovery wait: its success was
  # not required by the former fallback, and its failure generated repeated
  # warnings even though uninstall was safe to complete. Full readiness is
  # still required when restoring an owned backup or reconciling a journal.
  _VerifyLiveEndpoints_ preferred && _StubbyDaemonRunning_ || {
    _Fail_ 'Preferred authenticated Stubby identity/service not verified; uninstall blocked'
    return 1
  }
  # Success is summarized by the uninstall command; failures are reported above.
}

# An unconfigured installation must have no enrollment or managed state.
# Missing snapshots alone are insufficient evidence that WAN DNS was never changed.
_UninstallNeverEnrolled_() {
  local contents jobs hook
  [ ! -L "$STATE_DIR" ] || {
    _Fail_ 'Unsafe state directory (symlink); uninstall blocked'; return 1; }
  if [ -e "$STATE_DIR" ]; then
    [ -d "$STATE_DIR" ] || {
      _Fail_ 'Unexpected non-directory state path; uninstall blocked'; return 1; }
    # Installation readiness is not DNS ownership or recovery evidence.
    # All other saved state remains protected by the original guard.
    [ ! -L "$INSTALL_MARKER" ] || {
      _Fail_ 'Unsafe installation marker; uninstall blocked'; return 1; }
    contents="$(find "$STATE_DIR" -mindepth 1 ! -path "$INSTALL_MARKER" -print -quit 2>/dev/null)" || return 1
    [ -z "$contents" ] || {
      _Fail_ 'Unenrolled installation has saved state; refusing to discard possible DNS recovery evidence'
      return 1
    }
  fi
  [ ! -e "$PREF_RULELIST" ] && [ ! -L "$PREF_RULELIST" ] &&
    [ ! -e "$PREF_PROVIDERS" ] && [ ! -L "$PREF_PROVIDERS" ] || return 1
  hook="$HOOK_DIR/services-start"
  if [ -f "$hook" ] && [ ! -L "$hook" ]; then
    # The one ResolvGuard-owned services-start line is permitted even for
    # an unenrolled installation: it only restores the independent WebUI.
    # Refuse stray/modified references rather than deleting a foreign hook.
    if grep -F "$ROOT/resolvguard.sh" "$hook" >/dev/null 2>&1 ||
       grep -F '# RESOLVGUARD STARTUP' "$hook" >/dev/null; then
      _CheckOwnedStartupHook_ || return 1
      if ! grep -Fqx "$(_StartupHookLine_)" "$hook" ||
         [ "$(grep -Fc "$ROOT/resolvguard.sh" "$hook")" -ne 1 ]; then
        _Fail_ 'Unrecognized ResolvGuard services-start reference; uninstall blocked'
        return 1
      fi
    fi
  fi
  jobs="$(cru l 2>/dev/null)" || {
    _Fail_ 'Cannot confirm absence of ResolvGuard cron job; uninstall blocked'
    return 1
  }
  if printf '%s\n' "$jobs" | grep -E 'ResolvGuardHealth|ResolvGuard\.d/resolvguard\.sh' >/dev/null 2>&1; then
    _Fail_ 'Unenrolled installation still has a scheduled job; uninstall blocked'
    return 1
  fi
  return 0
}

_UninstallLocked_() {
  local never_enrolled
  # Admission is closed by the configuration lock held by _DoUnInstallation_.
  # Refuse deleting the add-on while an independent read-only inspector lives.
  if _ActiveInspectorSessions_; then
    _Fail_ 'An independent DNS inspector is still active; finish inspection before uninstall'
    return 1
  fi
  # Recovery of an already journaled managed switch takes precedence over
  # external synchronization. Do not strand an otherwise recoverable uninstall.
  if [ -e "$PENDING_TRANSACTION" ] || [ -L "$PENDING_TRANSACTION" ] ||
     [ -e "$RECOVERY_HOLD" ] || [ -L "$RECOVERY_HOLD" ]; then
    _RestorePreferredDNSLocked_ || return 1
  fi
  _SyncPreferredWANLocked_ || return 1
  _CheckOwnedStartupHook_ || return 1
  never_enrolled=0
  if [ ! -e "$PREF_RULELIST" ] && [ ! -L "$PREF_RULELIST" ] &&
     [ ! -e "$PREF_PROVIDERS" ] && [ ! -L "$PREF_PROVIDERS" ]; then
    _UninstallNeverEnrolled_ || return 1
    never_enrolled=1
    # Unenrolled installations cannot claim ownership of WAN DNS.
  else
    if [ "$(_ReadWANRulelist_)" = "$(cat "$PREF_RULELIST")" ]; then
      # The current ASUS selection is already preferred. Leave it untouched;
      # there is no reason to restart Stubby or revert a newer GUI choice.
      _VerifyLiveEndpoints_ preferred || {
        _Fail_ 'Current ASUS Strict DoT config not verified; uninstall blocked'; return 1; }
    else
      if ! _RestorePreferredDNSLocked_; then
        _Fail_ 'Managed backup restoration failed; installation retained'; return 1
      fi
    fi
    _VerifyPreferredDNSForUninstall_ || return 1
  fi

  _DisableScheduledMonitoring_ quiet || {
    _Fail_ 'Schedule cleanup failed; installation retained'
    return 1
  }
  _RemoveOwnedHooks_ || {
    _Fail_ 'Integration cleanup failed; installation retained'
    return 1
  }

  if [ "$never_enrolled" -eq 0 ]; then
    [ "$(_ReadWANRulelist_)" = "$(cat "$PREF_RULELIST")" ] &&
      _VerifyLiveEndpoints_ preferred || {
        _Fail_ 'Preferred WAN DNS changed during uninstall; installation retained'
        return 1
      }
  else
    _UninstallNeverEnrolled_ || return 1
  fi
  # Remove only ResolvGuard-owned WebUI resources before deleting the add-on.
  if { [ -f "$ROOT/ResolvGuard.asp" ] && [ ! -L "$ROOT/ResolvGuard.asp" ]; } ||
     { [ -f "$ROOT/webui/ResolvGuard.asp" ] && [ ! -L "$ROOT/webui/ResolvGuard.asp" ]; } ||
     { [ -f /jffs/scripts/service-event ] && [ ! -L /jffs/scripts/service-event ] &&
       { grep -Fq '# RESOLVGUARD' /jffs/scripts/service-event ||
         grep -Fq 'ResolvGuardManualCheck' /jffs/scripts/service-event ||
         grep -Fq 'ResolvGuardCfg' /jffs/scripts/service-event ||
         grep -Fq 'ResolvGuardDNSSEC' /jffs/scripts/service-event; }; }; then
    _RGWebUI_ unmount || {
      _Fail_ 'WebUI cleanup failed; installation retained for inspection'
      return 1
    }
  fi
  rm -rf "$ROOT" || {
    _Fail_ 'Failed to remove add-on files; inspect the remaining installation'
    return 1
  }
}

_DoUnInstallation_() {
  if [ "$ROOT" != '/jffs/addons/ResolvGuard.d' ]; then
    _Fail_ 'Uninstall is restricted to /jffs/addons/ResolvGuard.d'
    return 1
  fi
  if [ ! -e "$PREF_RULELIST" ] && [ ! -L "$PREF_RULELIST" ] &&
     [ ! -e "$PREF_PROVIDERS" ] && [ ! -L "$PREF_PROVIDERS" ]; then
    _ConfirmYesNo_ 'Uninstall ResolvGuard?' || return 1
  else
    _ConfirmYesNo_ 'Uninstall ResolvGuard? (restore managed DNS if needed)' || return 1
  fi

  if ! _AcquireWANLockForMaintenance_; then
    _Fail_ 'Unable to reserve WAN access for uninstall'
    return 1
  fi
  trap '_CleanupMaintenanceLocks_' EXIT
  trap 'exit 130' INT
  trap 'exit 143' HUP TERM
  # A scheduled probe may be active, but an uninstall must acquire both
  # locks before removing any shared installation or state files.
  if ! _AcquireConfigLock_; then
    _Fail_ 'Configuration commit in progress; uninstall deferred'
    _CleanupMaintenanceLocks_
    trap - EXIT HUP INT TERM
    return 1
  fi
  RG_CONFIG_LOCK_ALREADY_HELD=1
  if ! _UninstallLocked_; then
    _CleanupMaintenanceLocks_
    trap - EXIT HUP INT TERM
    return 1
  fi
  if ! _ReleaseConfigLock_; then
    _Fail_ 'Uninstall completed, but configuration lock release failed; inspect runtime state'
    exit 1
  fi
  RG_CONFIG_LOCK_ALREADY_HELD=0
  if ! _ReleaseWANLock_; then
    _Fail_ 'Add-on removed but WAN lock release failed; inspect runtime lock manually'
    exit 1
  fi
  if ! _ReleaseMaintenancePriority_; then
    _Fail_ 'Add-on removed but maintenance priority release failed; inspect runtime state'
    exit 1
  fi
  trap - EXIT HUP INT TERM
  if [ "$RUNTIME" = /tmp/resolvguard ]; then
    rm -rf "$RUNTIME" || _Say_ 'NOTICE: Temporary runtime cleanup incomplete.'
  fi
  _Say_ 'ResolvGuard: UNINSTALLED'
  exit 0
}

_SaveInspectedDNSCheck_() {
  local source host rr code count value mode expected_count expected_value
  local existing_row match_count key proposed status_colour
  source="$1"; host="$2"; rr="$3"; code="$4"; count="$5"; value="$6"
  case "$rr:$code" in
    A:NOERROR|AAAA:NOERROR|A:NXDOMAIN|AAAA:NXDOMAIN) : ;;
    *) _Fail_ 'Only successful NOERROR or intentional NXDOMAIN responses can become health checks'; return 1 ;;
  esac
  _IsValidDomain_ "$host" && _IsValidAnswerCount_ "$count" && _IsSafeToken_ "$value" || {
    _Fail_ 'Invalid selected response'; return 1;
  }
  expected_count=ANY; expected_value='-'
  if [ "$code" = NXDOMAIN ]; then
    [ "$count" = 0 ] || { _Fail_ 'Invalid NXDOMAIN count'; return 1; }
    expected_count=0
  else
    _Say_ ''
    _Say_ 'Choose how strictly to monitor this response:'
    _Say_ '  1. RCODE only (recommended for dynamic sites)'
    printf '  2. RCODE and exact answer count (%s)\n' "$count"
    if [ "$value" != '-' ]; then
      printf '  3. RCODE and exact address (%s)\n' "$value"
      _Say_ '  4. RCODE, address and count'
    fi
    _Say_ '  e. Finish without saving this health check (exit also works)'
    while :; do
      _Ask_ 'Rule precision' 1 choice || return 1
      mode="$(_NormalizeMenuChoice_ "$RG_ANSWER")"
      case "$mode" in
        1|2|E|EXIT) break ;;
        3|4) if [ "$value" != '-' ]; then break; fi ;;
      esac
      _Say_ '  Choose one of the displayed options, or enter e/exit.'
    done
    case "$mode" in
      1) : ;;
      2) expected_count="$count" ;;
      3|4)
        [ "$value" != '-' ] || { _Fail_ 'No address in the observed answer'; return 1; }
        case "$rr" in
          A) _IsValidIPv4_ "$value" || { _Fail_ 'Invalid IPv4 result'; return 1; } ;;
          AAAA) case "$value" in *:*) :;; *) _Fail_ 'Invalid IPv6 result'; return 1;; esac
            case "$value" in *[!0-9A-Fa-f:.]*) _Fail_ 'Invalid IPv6 result'; return 1;; esac ;;
        esac
        expected_value="$value"
        [ "$mode" != 4 ] || expected_count="$count"
        ;;
      E|EXIT) _Say_ 'No health check saved from this selection.'; return 2 ;;
      *) _Fail_ 'Invalid rule precision (choose a number or e/exit)'; return 1 ;;
    esac
  fi
  key="$host|$rr"
  proposed="$key|$code|$expected_count|$expected_value"
  match_count="$(awk -F'|' -v h="$host" -v t="$rr" '$1!~/^#/ && $1==h && $2==t {n++} END{print n+0}' "$CHECKS")"
  [ "$match_count" -le 1 ] || { _Fail_ 'Duplicate policy rows; resolve under Advanced Options'; return 1; }
  existing_row="$(awk -F'|' -v h="$host" -v t="$rr" '$1==h && $2==t {print; exit}' "$CHECKS")"
  _Say_ ''
  printf '  %s%sPROPOSED DNS HEALTH CHECK%s\n' "$RG_BOLD" "$RG_CYAN" "$RG_RESET"
  printf '  %-17s %s%s%s\n' 'Hostname:' "$RG_CYAN" "$host" "$RG_RESET"
  printf '  %-17s %s%s%s\n' 'Record type:' "$RG_BOLD" "$rr" "$RG_RESET"
  case "$code" in NOERROR) status_colour="$RG_GREEN" ;; *) status_colour="$RG_CYAN" ;; esac
  printf '  %-17s %s%s%s\n' 'Expected status:' "$status_colour" "$code" "$RG_RESET"
  printf '  %-17s %s%s%s\n' 'Answer count:' "$RG_YELLOW" "$expected_count" "$RG_RESET"
  printf '  %-17s %s%s%s\n' 'Required data:' "$RG_CYAN" "$expected_value" "$RG_RESET"
  printf '  %-17s %s%s%s (authenticated DoT)\n' 'Observed using:' "$RG_CYAN" "$source" "$RG_RESET"
  if [ -n "$existing_row" ]; then
    printf '\n  %s%sREPLACE%s existing check for %s%s%s\n' "$RG_BOLD" "$RG_YELLOW" "$RG_RESET" "$RG_CYAN" "$key" "$RG_RESET"
    printf '  Existing: %s\n' "$existing_row"
  else
    printf '\n  %s%sADD%s health check for %s%s%s\n' "$RG_BOLD" "$RG_GREEN" "$RG_RESET" "$RG_CYAN" "$key" "$RG_RESET"
  fi
  printf '  %sNote:%s Exact counts/addresses can change; policy approval will need renewal.\n' "$RG_YELLOW" "$RG_RESET"
  _ConfirmYesNo_ 'Save this DNS health check?' || return 1
  if [ "$existing_row" = "$proposed" ]; then
    _Say_ 'Already configured; no changes made.'
    return 0
  fi
  if [ -n "$existing_row" ]; then
    _ChangeTSVFile_ "$CHECKS" check edit "$key" "$proposed"
  else
    _ChangeTSVFile_ "$CHECKS" check add "$key" "$proposed"
  fi
}

_InspectAndSaveHealthCheck_() (
  local capture host selection row source_ip qname rr code count addr i available result_colour
  local mode recommended record_types save_status
  capture="$RUNTIME/inspect-selection-$$.tsv"
  [ ! -e "$capture" ] && [ ! -L "$capture" ] || { _Fail_ 'Inspector selection already exists'; return 1; }
  (umask 077; : > "$capture") || return 1
  trap 'rm -f "$RUNTIME/inspect-selection-$$.tsv"' EXIT HUP INT TERM
  _Say_ 'Live DNS Inspection and Guided Health Checks'
  _Say_ 'Enter a hostname or HTTP(S) URL. ResolvGuard queries every configured'
  _Say_ 'resolver through strict authenticated DoT, without changing WAN DNS.'
  _AskValidated_ 'Hostname or HTTP(S) URL' '' _IsInspectorInput_ || return 1
  host="$RG_ANSWER"
  mode="$(_GetRouterIPv6Mode_)"
  case "$mode" in
    enabled) recommended=BOTH; _Say_ '  IPv6 is enabled; A and AAAA recommended.' ;;
    disabled) recommended=A; _Say_ '  IPv6 is disabled; A recommended. AAAA remains available.' ;;
    *) recommended=A; _Say_ '  IPv6 state unknown; A recommended. AAAA remains available.' ;;
  esac
  _AskValidated_ 'Record types (A/AAAA/BOTH)' "$recommended" _IsInspectorRecordChoice_ upper || return 1
  record_types="$RG_ANSWER"
  if ! _InspectDNS_ "$host" "$record_types" all summary "$capture"; then
    _Say_ 'Some resolver responses failed. Only usable results are offered below.'
  fi
  [ -s "$capture" ] || { _Say_ 'No DNS responses to select.'; return 1; }
  while :; do
    _Say_ ''
    printf '  %s%sSELECT AN OBSERVED DNS RESPONSE%s\n' "$RG_BOLD" "$RG_CYAN" "$RG_RESET"
    i=0; available=0
    while IFS='|' read -r source_ip qname rr code count addr; do
      case "$rr:$code" in
        A:NOERROR|AAAA:NOERROR|A:NXDOMAIN|AAAA:NXDOMAIN)
          i=$((i+1)); available=$((available+1))
          case "$code" in NOERROR) result_colour="$RG_GREEN" ;; *) result_colour="$RG_CYAN" ;; esac
          printf '  %s%2d%s. %s%-15s%s %s%-4s%s %s%-9s%s %scount=%s%s' \
            "$RG_GREEN" "$i" "$RG_RESET" \
            "$RG_CYAN" "$source_ip" "$RG_RESET" \
            "$RG_BOLD" "$rr" "$RG_RESET" \
            "$result_colour" "$code" "$RG_RESET" \
            "$RG_YELLOW" "$count" "$RG_RESET"
          [ "$addr" = '-' ] || printf '  %sdata=%s%s' "$RG_CYAN" "$addr" "$RG_RESET"
          printf '\n'
          ;;
        *)
          printf '   --  %s%-15s%s %-4s %s%-9s%s (error; not selectable)\n' \
            "$RG_CYAN" "$source_ip" "$RG_RESET" "$rr" "$RG_RED" "$code" "$RG_RESET" ;;
      esac
    done < "$capture"
    [ "$available" -gt 0 ] || { _Say_ 'No successful DNS responses to save.'; return 1; }
    _Say_ '  Select a number only if you want to create a DNS health check.'
    _Say_ '  e. Finish inspection (exit also works)'
    while :; do
      _Ask_ 'Result number or e to finish' '' choice || return 1
      selection="$(_NormalizeMenuChoice_ "$RG_ANSWER")"
      case "$selection" in
        E|EXIT) _Say_ 'Inspection finished. No additional changes requested.'; return 0 ;;
        ''|*[!0-9]*|0) _Say_ '  Enter a displayed result number, or e/exit to finish.'; continue ;;
      esac
      # Bound input before integer comparison: huge numeric pastes are invalid.
      if [ "${#selection}" -gt 8 ] || [ "$selection" -gt "$available" ] || [ "$selection" -lt 1 ]; then
        _Say_ '  Result number out of range. Please try again.'
        continue
      fi
      break
    done
    row="$(awk -F'|' -v n="$selection" '
        ($3=="A" || $3=="AAAA") && ($4=="NOERROR" || $4=="NXDOMAIN") {if (++i==n) {print;exit}}' "$capture")"
    [ -n "$row" ] || { _Fail_ 'Selected result unavailable'; return 1; }
    IFS='|' read -r source_ip qname rr code count addr <<EOF_RG_PICK
$row
EOF_RG_PICK
    if _SaveInspectedDNSCheck_ "$source_ip" "$qname" "$rr" "$code" "$count" "$addr"; then
      :
    else
      save_status=$?
      # A cancelled precision selection is a normal return, not a wizard failure.
      [ "$save_status" -ne 2 ] || return 0
      return "$save_status"
    fi
    if ! _ConfirmYesNo_ 'Add another health check from these results?' quiet; then
      return 0
    fi
  done
)

# Shared diagnostic action used from the merged read-only monitoring menu.
_ShowDiscoveredProvidersAndPools_() {
  if _DiscoverResolvers_ && _PrepareResolverPools_; then
    _Say_ 'Resolver pools:'; cat "$POOLS"
  else
    _Say_ 'Resolver discovery: BUSY or WAN verification pending. Retry shortly.'
  fi
}

_ShowAdvancedSettingsMenu_() {
  local choice
  while :; do
    _ShowHeader_ 'Maintenance & Recovery'
    _PrintMenuItem_ re 'Restore Enrolled Preferred WAN DNS'
    _PrintMenuItem_ up 'Check for Updates'
    _PrintMenuItem_ dp 'Check / Install bind-dig'
    _PrintMenuItem_ un 'Uninstall ResolvGuard'
    _PrintMenuItem_ e 'Back'
    _PrintMenuFooter_
    IFS= read -r choice || return 0
    choice="$(_NormalizeMenuChoice_ "$choice")"
    printf '\n'
    case "$choice" in
      RE) _RestorePreferredDNS_; _PromptEnter_ ;;
      DP) _EnsureDigDependency_; _PromptEnter_ ;;
      UP)
        if _ManageOnlineUpdate_ status && [ "${UPDATE_AVAILABLE:-0}" = 1 ]; then
          if _ConfirmYesNo_ 'Install available update?'; then
            if _ManageOnlineUpdate_ update; then
              # The verified updater runs in a subshell. Its WAN/configuration
              # locks and cleanup traps finish before control returns here.
              # Replace this running menu rather than displaying the old
              # SCRIPT_VERSTAG after installing a newer script on disk.
              _Say_ 'Restarting ResolvGuard...'
              exec /bin/sh "$ROOT/resolvguard.sh" menu

              # exec does not return on success. This is only a fallback if
              # the shell cannot start the installed script.
              _Fail_ 'Unable to restart the updated ResolvGuard script'
            fi
          fi
        fi
        _PromptEnter_
        ;;
      UN) _DoUnInstallation_; _PromptEnter_ ;;
      E|EXIT) return 0 ;;
      *) _ShowInvalidSelection_ ;;
    esac
  done
}

# Summarize only the pool types actually prepared; an empty independent
# backup list must never be described as having independent backups.
_DescribeAlternatePools_() {
  awk -F'|' '
    $1 ~ /^wanpool[0-9]+$/ {wan++}
    $1 ~ /^backup[0-9]+$/ {independent++}
    END {printf "%d WAN-derived, %d independent\n", wan+0, independent+0}
  ' "$POOLS"
}

# Keep status values aligned and highlight their meaning only in a terminal.
# _ShowHeader_ has already initialized the menu palette. The same function
# emits plain text when stdout is redirected or NO_COLOR is set.
_PrintQuickStatusRow_() {
  local label value colour

  label="$1"
  value="$2"
  colour="${3:-}"

  printf '  %-23s %s%s%s\n' "$label" "$colour" "$value" "$RG_RESET"
}

_ShowQuickStatus_() {
  local active mode approval pool_summary sync_ok
  local pool_colour mode_colour approval_colour

  # View Status must also work when Quick Setup preferred enrollment is declined.
  # The optional filtered-pool note below reads active even in that state.
  active='NOT ENROLLED'
  sync_ok=1
  _ShowHeader_ 'Protection Status'

  # A concurrent DNS operation must not cause the menu to reclaim a WAN lock.
  # Continue to show a read-only snapshot when synchronization is unavailable.
  if ! _SyncPreferredWAN_; then
    sync_ok=0
    printf '\n  %s%sNOTICE: STATUS TEMPORARILY LIMITED%s\n' \
      "$RG_YELLOW" "$RG_BOLD" "$RG_RESET"
    _Say_ '  DNS operation active or WAN synchronization unverified.'
    _Say_ '  Showing read-only status; alternate pool discovery is deferred.'
  fi

  _Say_ ''

  if [ -r "$PREF_RULELIST" ] && [ -r "$PREF_PROVIDERS" ]; then
    active="$(_GetActiveWANPool_ 2>/dev/null)" || active='UNKNOWN / EXTERNAL CHANGE'

    if [ "$sync_ok" -eq 0 ]; then
      active="$(_GetWANLockDisplay_ 2>/dev/null)" || active='WAN NOT VERIFIED'
    fi

    case "$active" in
      preferred)
        pool_colour="$RG_GREEN"
        ;;
      filtered1|filtered2)
        pool_colour="$RG_YELLOW"
        ;;
      *'PROGRESS'*|*'NOT VERIFIED'*)
        pool_colour="$RG_YELLOW"
        ;;
      *)
        pool_colour="$RG_RED"
        ;;
    esac

    _PrintQuickStatusRow_ 'WAN DNS pool:' "$active" "$pool_colour"
    _PrintQuickStatusRow_ 'Preferred snapshot:' 'SAVED' "$RG_GREEN"
  else
    _PrintQuickStatusRow_ 'WAN DNS pool:' 'NOT ENROLLED' "$RG_YELLOW"
    _PrintQuickStatusRow_ 'Preferred snapshot:' 'NOT SET UP' "$RG_RED"
  fi

  if [ ! -r "$SCHEDULE_MARKER" ]; then
    mode='INACTIVE'
    mode_colour="$RG_YELLOW"
  elif _CheckAutomaticFailoverAuthorization_ >/dev/null 2>&1; then
    mode='AUTOMATIC FAILOVER ON'
    mode_colour="$RG_GREEN"
  elif [ -r "$AUTO_FAILOVER_MARKER" ]; then
    mode='POLICY SAFETY HOLD'
    mode_colour="$RG_RED"
  else
    mode='MONITORING ONLY'
    mode_colour="$RG_CYAN"
  fi
  _PrintQuickStatusRow_ 'Protection:' "$mode" "$mode_colour"

  if [ -r "$SCHEDULE_MARKER" ]; then
    _PrintQuickStatusRow_ 'Monitoring:' \
      "EVERY $SCHEDULE_INTERVAL_MINUTES MIN" "$RG_GREEN"
  else
    _PrintQuickStatusRow_ 'Monitoring:' 'OFF' "$RG_YELLOW"
  fi

  approval="$(_GetPolicyApprovalState_ 2>/dev/null)" || :
  case "$approval" in
    VALID\ \(*)
      approval='VALID'
      approval_colour="$RG_GREEN"
      ;;
    MISSING*)
      approval_colour="$RG_YELLOW"
      ;;
    *)
      approval_colour="$RG_RED"
      ;;
  esac
  _PrintQuickStatusRow_ 'Policy approval:' "${approval:-UNKNOWN}" "$approval_colour"

  if [ "$sync_ok" -eq 0 ]; then
    _PrintQuickStatusRow_ 'Alternate pools:' 'BUSY / NOT VERIFIED' "$RG_YELLOW"
  elif _PrepareProviders_ >/dev/null 2>&1 && _PrepareResolverPools_; then
    pool_summary="$(_DescribeAlternatePools_)" || pool_summary='UNAVAILABLE'
    _PrintQuickStatusRow_ 'Alternate pools:' "$pool_summary" "$RG_CYAN"
  else
    _PrintQuickStatusRow_ 'Alternate pools:' 'NOT READY' "$RG_RED"
  fi

  if [ "$sync_ok" -eq 1 ]; then
    case "$active" in
      filtered1|filtered2)
        printf '\n  %sNOTE:%s A filtered pool excludes one or more preferred resolvers.\n' \
          "$RG_YELLOW" "$RG_RESET"
        _Say_ '  See Advanced Options > Monitoring & Diagnostics > Full Technical Status.'
        ;;
    esac
  fi

  _Say_ ''
}

_ConfigureQuickBackup_() {
  local selected name ip1 ip2 host proposed staged recursive_unbound
  recursive_unbound=0
  if _RecursiveUnboundProduction_; then recursive_unbound=1; fi
  _PrepareProviders_ && _PrepareResolverPools_ || return 1
  if awk -F'|' '$1 ~ /^(backup|wanpool)[0-9]+$/ {found=1} END{exit !found}' "$POOLS"; then
    _ShowSetupStep_ 2 'ALTERNATE DNS POOLS'
    printf '  %sConfigured alternate pools: %s%s\n' "$RG_GREEN" "$(_DescribeAlternatePools_)" "$RG_RESET"
    if [ "$recursive_unbound" -eq 1 ]; then
      _Say_ '  Recursive Unbound: saved WAN DoT backups will not activate automatically.'
      _Say_ '  Monitoring Only does not change Unbound or its routing.'
    fi
    return 0
  fi
  if awk -F'|' '$1 !~ /^#/ && $1!="" {found=1} END{exit !found}' "$EXTRA_PROVIDERS"; then
    _Fail_ 'Existing custom entries are not usable. Review Backup DoT Resolvers under Advanced Options > DNS Configuration.'
    return 1
  fi
  while :; do
    _ShowSetupStep_ 2 'BACKUP DNS'
    if [ "$recursive_unbound" -eq 1 ]; then
      _Say_ '  Recursive Unbound: backups are saved for WAN DoT, not Unbound.'
      _Say_ '  Monitoring Only will not activate these backups automatically.'
    fi
    _PrintBackupPresetChoices_
    if awk -F'|' '$1 ~ /^wan[0-9]+$/ && $3=="dns.google" {found=1} END{exit !found}' "$PREF_PROVIDERS"; then
      proposed=cs
    else
      proposed=go
    fi
    _Ask_ 'Backup provider' "$proposed" || return 1
    selected="$(_NormalizeMenuChoice_ "$RG_ANSWER")"
    case "$selected" in
      GO|CS|QS)
        _SetBackupPreset_ "$selected" || return 1
        name="$RG_PRESET_NAME"; ip1="$RG_PRESET_IP1"; ip2="$RG_PRESET_IP2"; host="$RG_PRESET_HOST" ;;
      CD)
        _ShowBackupResolversMenu_
        _PrepareProviders_ && _PrepareResolverPools_ || return 1
        if awk -F'|' '$1 ~ /^backup[0-9]+$/ {found=1} END{exit !found}' "$POOLS"; then
          printf '\n  %sCustom backup DNS saved.%s\n' "$RG_GREEN" "$RG_RESET"
          return 0
        fi
        _Say_ '  No independent backup configured. Choose a preset or add a custom resolver.'
        continue ;;
      *) _Say_ 'Choose go, cs, qs, or cd.'; continue ;;
    esac
    if awk -F'|' -v h="$host" '$1 ~ /^wan[0-9]+$/ && $3==h {found=1} END{exit !found}' "$PREF_PROVIDERS"; then
      _Say_ "That provider is already your preferred WAN DNS. Choose a different provider."
      continue
    fi
    break
  done
  printf '\n  %sSelected:%s %s (%s, %s)\n' "$RG_BOLD" "$RG_RESET" "$name" "$ip1" "$ip2"
  _ConfirmYesNo_ 'Use this backup DNS?' || return 1
  (
    _AcquireWANLock_ || { _Fail_ 'Another WAN operation is running'; exit 1; }
    trap '_ReleaseWANLock_ >/dev/null 2>&1 || :' EXIT HUP INT TERM
    _CheckConfigurationSafety_ || exit 1
    staged="$EXTRA_PROVIDERS.rg-stage.$$"
    [ ! -e "$staged" ] && [ ! -L "$staged" ] || exit 1
    cp "$EXTRA_PROVIDERS" "$staged" || exit 1
    printf 'quickbackup1|%s|%s|853\nquickbackup2|%s|%s|853\n' \
      "$ip1" "$host" "$ip2" "$host" >> "$staged" || exit 1
    _CommitConfigurationLocked_ "$EXTRA_PROVIDERS" "$staged" >/dev/null
  ) || return 1
  _PrepareProviders_ && _PrepareResolverPools_ || return 1
  awk -F'|' '$1 ~ /^backup[0-9]+$/ {found=1} END{exit !found}' "$POOLS" || {
    _Fail_ 'No independent backup pool was created'; return 1; }
  printf '  %sBackup saved.%s\n' "$RG_GREEN" "$RG_RESET"
}

_RunQuickSetupWizard_() {
  _ShowHeader_ 'Quick Setup'
  _EnsureDigDependency_ quiet || return 1
  _ShowSetupStep_ 1 'PREFERRED DNS'
  _SyncPreferredWAN_ || return 1
  _ValidateConfiguration_ >/dev/null || return 1
  if [ "$ROOT" = "$INSTALL_ROOT" ]; then
    _InstallLauncher_ >/dev/null 2>&1 || :
  fi
  [ "$(_ReadNVRAM_ dnspriv_enable)" = 1 ] &&
    [ "$(_ReadNVRAM_ dnspriv_profile)" = 1 ] && _IsStrictProductionDoT_ || {
      _Fail_ 'Enable Strict DNS Privacy in ASUSWRT-Merlin before setup'; return 1; }
  _PrepareProviders_ || return 1
  if [ ! -r "$PREF_RULELIST" ] || [ ! -r "$PREF_PROVIDERS" ]; then
    # Never offer a partial preferred/restore point: match the entire live
    # NVRAM resolver list to the active firmware-generated Stubby identities.
    local verified configured
    verified="$RUNTIME/quicksetup-verified-$$"
    configured="$RUNTIME/quicksetup-configured-$$"
    if ! _BuildLivePreferredProviders_ "$(_ReadWANRulelist_)" "$verified"; then
      rm -f "$verified"
      _Fail_ 'Complete IPv4/IPv6 preferred DNS could not be verified; enrollment refused'
      return 1
    fi

    awk -F'|' '
      $1 ~ /^wan[0-9]+$/ {
        print
      }
    ' "$PROVIDERS" > "$configured"

    # Legacy saved snapshots have a fifth field; the active probe roster
    # deliberately has four. Compare only the endpoint identities.
    if ! awk -F'|' '
      NR==FNR { expected[FNR]=$1 "|" tolower($2) "|" tolower($3) "|" $5; n++; next }
      { seen++; if (expected[FNR] != $1 "|" tolower($2) "|" tolower($3) "|" $4) wrong=1 }
      END {exit (wrong || n==0 || seen!=n)?1:0}
    ' "$verified" "$configured"; then
      rm -f "$verified" "$configured"
      _Fail_ 'Configured Stubby and WAN preferred resolver lists differ; enrollment refused'
      return 1
    fi
    rm -f "$verified" "$configured"
    printf '  %sCurrent router DNS (Strict DoT):%s\n' "$RG_BOLD" "$RG_RESET"
    awk -F'|' -v col="$RG_CYAN" -v reset="$RG_RESET" \
      '$1 ~ /^wan[0-9]+$/ {printf "    %s%-39s%s %s\n",col,$2,reset,$3}' "$PROVIDERS"
    _Say_ '  Enrollment saves these existing WAN DoT resolvers as a restore point.'
    _Say_ '  It does NOT change ASUS WAN DNS, Unbound, or DNS routing.'
    if _RecursiveUnboundProduction_; then
      _Say_ '  Recursive Unbound uses a separate DNS path, not this WAN DoT pool.'
      _ConfirmYesNo_ 'Save as preferred WAN DoT monitoring pool?' || return 1
    else
      _ConfirmYesNo_ 'Save as preferred WAN DoT pool?' || return 1
    fi
    _EnrollPreferredDNS_ >/dev/null || return 1
    printf '  %sPreferred DNS saved.%s\n' "$RG_GREEN" "$RG_RESET"
  else
    printf '  %sPreferred DNS already saved.%s\n' "$RG_GREEN" "$RG_RESET"
  fi
  [ "$(_GetActiveWANPool_ 2>/dev/null)" = preferred ] || {
    _Fail_ 'WAN DNS is not on the enrolled preferred pool. Restore it through Advanced Options > Maintenance first.'
    return 1
  }
  _ConfigureQuickBackup_ || return 1
  _ShowSetupStep_ 3 'DNS CHECKS & PROTECTION'
  _InitializeDefaultDNSPolicy_ || return 1
  if awk -F'|' '
      $0 !~ /^#/ && NF {n++; if ($0 != "a.root-servers.net|A|NOERROR|AT_LEAST_1|-" &&
        $0 != "a.root-servers.net|AAAA|NOERROR|ANY|-") bad=1}
      END {exit !(n>=1 && n<=2 && !bad)}' "$CHECKS"; then
    if grep -Fqx 'a.root-servers.net|AAAA|NOERROR|ANY|-' "$CHECKS"; then
      _Say_ '  Health checks: a.root-servers.net (A at least 1, AAAA RCODE only)'
    else
      _Say_ '  Health checks: a.root-servers.net (A at least 1)'
    fi
  else
    _Say_ '  Your saved DNS health checks will be used.'
  fi
  if _ConfirmYesNo_ 'Customize health checks now?' quiet; then
    _InspectAndSaveHealthCheck_ || {
      _Say_ '  No changes saved; existing checks will be used.'
    }
  fi
  # Discover the current Unbound mode AFTER saved setup choices, not just
  # once during installation. Recursive Unbound cannot use automatic WAN
  # failover; go straight to Monitoring Only without requesting policy consent,
  # invoking the failover command, or asking a redundant fallback question.
  # Scheduled monitoring remains independently read-only and may be disabled
  # later through Monitoring Settings.
  if _RecursiveUnboundProduction_; then
    _Say_ '  Recursive Unbound detected: automatic WAN failover is unavailable.'
    _Say_ '  Selecting Monitoring Only for external DoT checks.'
    _EnableScheduledMonitoring_ confirmed quiet || return 1
    printf '  %sMONITORING ONLY%s  Scheduled checks ON; WAN switching OFF.\n' "$RG_CYAN" "$RG_RESET"
    return 0
  fi

  # Disclose domain-scoped DNS bypasses only when considering automatic WAN
  # switching. Recursive Unbound does not use the direct DNSMasq -> Stubby path.
  _ShowDNSMasqScopedSetupWarning_

  if [ -r "$AUTO_FAILOVER_MARKER" ] && _CheckAutomaticFailoverAuthorization_ >/dev/null 2>&1; then
    printf '  %sAutomatic failover already enabled.%s\n' "$RG_GREEN" "$RG_RESET"
    return 0
  fi
  _EnableAutomaticFailover_ quick || {
    if _ConfirmYesNo_ 'Start scheduled DNS checks without automatic failover?' quiet; then
      _EnableScheduledMonitoring_ confirmed quiet || return 1
      printf '  %sMONITORING ONLY%s  Scheduled checks ON; WAN switching OFF.\n' "$RG_CYAN" "$RG_RESET"
      return 0
    fi
    if [ -r "$SCHEDULE_MARKER" ]; then
      _Say_ '  Existing scheduled monitoring remains enabled; WAN switching stays off.'
    else
      _Say_ '  INACTIVE: Scheduled monitoring OFF; automatic failover OFF.'
    fi
    # Declining both optional operating modes is an intentional setup choice,
    # not a validation failure. Enrollment and saved checks remain available.
    return 0
  }
  # _EnableAutomaticFailover_ has already reported the active mode; the caller
  # reports onboarding completion once after its marker is written.

}

# Installation-complete means only that the add-on is published. Preferred DNS
# enrollment happens during step 1 of Quick Setup, before the wizard can finish.
# Neither enrollment nor the default checks nor operating-mode markers can
# prove that the operator completed all onboarding prompts: both operating
# modes may intentionally be declined. Store a separate completion record.
_IsQuickSetupComplete_() {
  [ -f "$QUICK_SETUP_MARKER" ] && [ ! -L "$QUICK_SETUP_MARKER" ] &&
    grep -Fx 'ResolvGuard Quick Setup complete' "$QUICK_SETUP_MARKER" >/dev/null 2>&1
}

_RecordQuickSetupComplete_() {
  local staged
  _IsQuickSetupComplete_ && return 0
  # Do not replace or follow a malformed or symlinked completion record.
  [ ! -e "$QUICK_SETUP_MARKER" ] && [ ! -L "$QUICK_SETUP_MARKER" ] || {
    _Fail_ 'Unsafe Quick Setup completion record; inspect saved state before retrying'; return 1;
  }
  [ -d "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ] || {
    _Fail_ 'Installation state directory is missing or unsafe'; return 1;
  }
  staged="$STATE_DIR/.quick-setup-complete.$$"
  [ ! -e "$staged" ] && [ ! -L "$staged" ] || return 1
  if ! (umask 077; set -C; printf 'ResolvGuard Quick Setup complete\n' > "$staged"); then
    rm -f "$staged"
    _Fail_ 'Could not stage Quick Setup completion'; return 1
  fi
  if ! ln "$staged" "$QUICK_SETUP_MARKER" 2>/dev/null; then
    rm -f "$staged"
    _Fail_ 'Could not record Quick Setup completion'; return 1
  fi
  rm -f "$staged" || _Say_ 'NOTICE: Quick Setup temporary record needs cleanup.'
  return 0
}

_QuickSetup_() {
  # An explicit CLI quick-setup request may rerun onboarding. A valid completion
  # record hides the main-menu entry but must not block this intentional action.
  # Still reject an invalid or symlinked record instead of replacing it.
  if ! _IsQuickSetupComplete_; then
    if [ -e "$QUICK_SETUP_MARKER" ] || [ -L "$QUICK_SETUP_MARKER" ]; then
      _Fail_ 'Invalid Quick Setup completion record; use Maintenance & Recovery to inspect state'
      return 1
    fi
  fi
  _RunQuickSetupWizard_ || return 1
  _RecordQuickSetupComplete_ || return 1
  _Say_ 'Quick Setup: COMPLETE'
}

# A newly installed script starts its onboarding once. Subsequent launches of
# an installed but incompletely onboarded script leave Quick Setup selectable, rather than forcing
# a repeated interactive wizard (which could prevent ordinary diagnostics).
_StartFirstRunSetup_() {
  _Say_ 'Starting initial ResolvGuard Quick Setup.'
  if ! _QuickSetup_; then
    _Say_ 'Quick Setup did not complete. You can resume it from the main menu.'
  fi
}

_ShowAdvancedOptionsMenu_() {
  local choice
  while :; do
    _ShowHeader_ 'Advanced Options'
    _PrintMenuItem_ dc 'DNS Configuration, Health Checks and Resolvers'
    _PrintMenuItem_ md 'Monitoring, Diagnostics & Logs'
    _PrintMenuItem_ mr 'Maintenance & Recovery'
    _PrintMenuItem_ e 'Back'
    _PrintMenuFooter_
    IFS= read -r choice || return 0
    choice="$(_NormalizeMenuChoice_ "$choice")"
    printf '\n'
    case "$choice" in
      DC) _ShowConfigurationMenu_ ;;
      # Backwards-compatible hidden alias: dt opens the merged diagnostics menu.
      MD|DT) _ShowMonitoringDiagnosticsMenu_ ;;
      MR) _ShowAdvancedSettingsMenu_ ;;
      E|EXIT) return 0 ;;
      *) _ShowInvalidSelection_ ;;
    esac
  done
}

_ToggleAutomaticFailover_() {
  if _RecursiveUnboundProduction_; then
    _Fail_ 'WAN failover disabled in recursive Unbound mode. Use Monitoring Only until Unbound forwards to Stubby.'
    return 1
  fi
  if [ -r "$AUTO_FAILOVER_MARKER" ]; then
    _DisableAutomaticFailover_
  elif [ ! -r "$PREF_RULELIST" ] || [ ! -r "$PREF_PROVIDERS" ]; then
    if _IsQuickSetupComplete_; then
      _Fail_ 'Preferred DNS enrollment is missing. Inspect the installation and recovery state; automatic failover remains off.'
      return 1
    fi
    _Say_ 'First-time setup is not complete. Opening Quick Setup.'
    _QuickSetup_
  else
    _PrepareProviders_ && _PrepareResolverPools_ || return 1
    if ! awk -F'|' '$1 ~ /^(backup|wanpool)[0-9]+$/ {found=1} END{exit !found}' "$POOLS"; then
      if _IsQuickSetupComplete_; then
        _Fail_ 'No alternate DNS pool is configured. Add backup resolvers in Advanced Options > DNS Configuration.'
        return 1
      fi
      _Say_ 'No alternate WAN pool is configured. Opening incomplete Quick Setup.'
      _QuickSetup_
    else
      _EnableAutomaticFailover_
    fi
  fi
}

# Blank Enter at any selection menu is invalid; only e/exit navigates.
# Defaults and confirmation prompts intentionally retain their own Enter semantics.
_MainMenu_() {
  local choice state policy_action
  while :; do
    _ShowHeader_ 'Main Menu'
    if ! _IsQuickSetupComplete_; then
      _PrintMenuItem_ qs 'Quick Setup (Complete Initial Setup)'
    fi
    if _RecursiveUnboundProduction_; then
      state='DISABLED (RECURSIVE UNBOUND)'
    elif _CheckAutomaticFailoverAuthorization_ >/dev/null 2>&1; then
      state='ON'
    elif [ -r "$AUTO_FAILOVER_MARKER" ]; then
      state='SAFETY HOLD'
    else
      state='OFF'
    fi
    if _RecursiveUnboundProduction_; then
      _PrintMenuItem_ af "Automatic DNS Failover: $state"
    else
      _PrintMenuItem_ af "Automatic DNS Failover: $state (Toggle)"
    fi
    # Read the approval record itself, not the failover marker: a CHANGED,
    # MISSING, INVALID or BLOCKED approval needs review; only VALID can revoke.
    # Remember the rendered action so a concurrent WebUI policy change cannot
    # silently turn an expected approval into revocation (or vice versa).
    if _GetPolicyApprovalState_ >/dev/null 2>&1; then
      policy_action='revoke'
      _PrintMenuItem_ pa 'DNS Policy Approval: REVOKE (Approved)'
    else
      policy_action='approve'
      _PrintMenuItem_ pa 'DNS Policy Approval: APPROVE (Approval Required)'
    fi
    _PrintMenuItem_ vs 'View Status'
    _PrintMenuItem_ ch 'Check DNS Health Now'
    _PrintMenuItem_ in 'Inspect Live DNS'
    _PrintMenuItem_ ad 'Advanced Options'
    _PrintMenuItem_ e 'Exit'
    _PrintMenuFooter_
    IFS= read -r choice || return 0
    choice="$(_NormalizeMenuChoice_ "$choice")"
    printf '\n'
    case "$choice" in
      QS)
        if _IsQuickSetupComplete_; then
          _Say_ 'Quick Setup is complete; use the individual configuration menu options.'
        else
          _QuickSetup_
        fi
        _PromptEnter_ ;;
      AF) _ToggleAutomaticFailover_; _PromptEnter_ ;;
      PA)
        # Never choose the opposite operation when the policy has changed
        # between rendering the menu and the administrator's selection.
        if [ "$policy_action" = revoke ]; then
          if _GetPolicyApprovalState_ >/dev/null 2>&1; then
            _RevokePolicy_
          else
            _Say_ 'DNS policy changed since this menu was displayed. Review the refreshed menu.'
          fi
        else
          if _GetPolicyApprovalState_ >/dev/null 2>&1; then
            _Say_ 'DNS policy became approved since this menu was displayed. Review the refreshed menu.'
          else
            # Approval of a changed policy may release an existing safety hold
            # when unattended switching was previously enabled. Make that
            # effect explicit before the unchanged review/consent workflow.
            if [ -r "$AUTO_FAILOVER_MARKER" ] && [ -r "$SCHEDULE_MARKER" ]; then
              _Say_ 'WARNING: Reapproving this policy may immediately resume automatic WAN switching.'
            fi
            _ApprovePolicy_
          fi
        fi
        _PromptEnter_ ;;
      VS) _ShowQuickStatus_; _PromptEnter_ ;;
      CH) _ValidateConfiguration_ >/dev/null && _RunDNSHealthCheck_; _PromptEnter_ ;;
      IN) _InspectAndSaveHealthCheck_; _PromptEnter_ ;;
      AD) _ShowAdvancedOptionsMenu_ ;;
      E|EXIT) return 0 ;;
      *) _ShowInvalidSelection_ ;;
    esac
  done
}

# Direct CLI operations on the installed path must not bypass the installer.
# Boot and scheduled jobs must never prompt for dependencies or install Entware.
case "${1:-menu}" in
  install|menu|uninstall|amtmupdate|develop|stable|help|-h|--help) : ;;
  startup|scheduled-check)
    _IsInstallationComplete_ || { _Fail_ 'Install ResolvGuard before enabling unattended operation'; exit 1; } ;;
  service-event)
    # ASUS already invoked an installed service hook. Never auto-install an
    # addon as a side effect of a firmware event.
    [ "$ROOT" = "$INSTALL_ROOT" ] && _IsInstallationComplete_ || exit 1 ;;
  *) if [ "$ROOT" = "$INSTALL_ROOT" ]; then
      _IsInstallationComplete_ || _InstallResolvGuard_ || exit 1
     fi ;;
esac

# When an older stable updater replaces only resolvguard.sh, it cannot invoke
# code introduced by the new script. On the NEXT installed execution (manual
# or cron), self-heal the missing ASP and Merlin mount using the installed
# script's channel. The installed SCRIPT_BRANCH -> UPDATE_CHANNEL mapping
# selects raw dev/ResolvGuard.asp or raw main/ResolvGuard.asp, never the source
# branch of an earlier channel-switch command.
# Keep uninstall, recovery, WebUI unmount, and amtm offline capability probing
# free of implicit WebUI downloads or mount operations.
case "${1:-menu}" in
  scheduled-check) _MaybeRepairWebUIOnInvocation_ background ;;
  configure|quick-setup|dependencies|deps|schedule|policy|validate|enroll|pools|discover|check|probe|status)
    _MaybeRepairWebUIOnInvocation_ ;;
  amtmupdate)
    [ "${2:-update}" = check ] || _MaybeRepairWebUIOnInvocation_ ;;
  develop)
    [ "$UPDATE_CHANNEL" != development ] || _MaybeRepairWebUIOnInvocation_ ;;
  stable)
    [ "$UPDATE_CHANNEL" != stable ] || _MaybeRepairWebUIOnInvocation_ ;;
esac

case "${1:-menu}" in
  install)
    _InstallResolvGuard_ || exit 1
    if ! _IsQuickSetupComplete_; then _StartFirstRunSetup_; fi
    _MainMenu_ ;;
  menu)
    if ! _IsInstallationComplete_; then
      _InstallResolvGuard_ || exit 1
      _StartFirstRunSetup_
    else
      _BootstrapExistingWebUI_ || :
    fi
    _MainMenu_ ;;
  configure) _ShowConfigurationMenu_ ;;
  quick-setup) _QuickSetup_ ;;
  dependencies|deps) _EnsureDigDependency_ ;;
  uninstall) _DoUnInstallation_ ;;
  amtmupdate) _ManageOnlineUpdate_ "${2:-update}" ;;
  develop|stable) _SwitchReleaseChannel_ "$1" ;;
  schedule) _ManageScheduledMonitoring_ "${2:-status}" ;;
  policy) _ManagePolicy_ "${2:-status}" ;;
  startup) _ScheduleStartup_ ;;
  scheduled-check) _RunScheduledCheck_ ;;
  service-event)
    [ "$ROOT" = "$INSTALL_ROOT" ] && _IsInstallationComplete_ || exit 1
    _RGServiceEvent_ "${2:-}" "${3:-}" ;;
  webui)
    case "${2:-status}" in
      config-run) _RGWebConfig_ apply ;;
      config-snapshot) _RGWebConfig_ snapshot ;;
      *) _RGWebUI_ "${2:-status}" ;;
    esac ;;
  validate) (
    PROVIDERS="$RUNTIME/providers-validation-$$.tsv"
    trap 'rm -f "$RUNTIME/providers-validation-$$.tsv"' EXIT HUP INT TERM
    _ValidateConfiguration_
  ) ;;
  enroll) _EnrollPreferredDNS_ ;;
  restore) _RestorePreferredDNS_ ;;
  pools) _SyncPreferredWAN_ && _PrepareProviders_ && _PrepareResolverPools_ && cat "$POOLS" ;;
  discover) _DiscoverResolvers_ ;;
  check) _RunDNSHealthCheck_ ;;
  probe) _InspectDNS_ "${2:-}" "${3:-BOTH}" "${4:-all}" "${5:-summary}" ;;
  dnssec) _RunDNSSECDiagnostics_ "${2:-all}" ;;
  dnssec-monitor) _ManageDNSSECMonitor_ "${2:-status}" ;;
  dnssec-plan) _RunDNSSECPoolPlanner_ ;;
  status) _ShowStatus_ ;;
  help|-h|--help)
    cat <<HELP
ResolvGuard v$SCRIPT_VERSION (WAN DNS-over-TLS monitoring and failover)
Usage: sh $ROOT/resolvguard.sh [install|menu|quick-setup|dependencies|configure|uninstall|discover|validate|enroll|pools|check|status|restore|probe <hostname-or-URL> [BOTH|TYPE] [provider-id|all] [summary|full]|dnssec [all|provider-id]|dnssec-monitor [status|enable|disable|run]|dnssec-plan|schedule [status|enable|disable|logs]|startup|webui [bootstrap|mount|unmount|publish|status]|policy [status|approve|revoke]|amtmupdate [check|status|update]|develop|stable]

No arguments: if installation is needed, install and offer Quick Setup once; otherwise open the SSH menu. An incomplete setup remains selectable from the menu. e or exit leaves the current menu.
install verifies prerequisites (including optional bind-dig installation), initializes missing config, and publishes the main script only after preparation succeeds.
A failed first-time install removes an initially placed script; an existing DNS-enrolled installation is never removed on failed prerequisite repair.
Quick Setup runs after first installation; if cancelled, it remains on the menu until completed. After completion, use the dedicated menu options, or deliberately rerun the wizard using the quick-setup CLI command.
Default INACTIVE before Quick Setup: no scheduled monitoring and no automatic WAN DNS changes.
When recursive Unbound serves LAN DNS, Quick Setup skips automatic-failover approval and starts read-only scheduled external DoT Monitoring Only; this can later be disabled from Monitoring Settings.
Manual restoration is available through Maintenance & Recovery.
The preferred WAN snapshot and transaction journal live in ResolvGuard.d/state.
Probes use short-lived local authenticated DoT resolvers.
Monitored hostnames are NEVER forwarded through separate DNS routes.
dnssec performs three on-demand read-only DNSSEC checks against each selected authenticated DoT resolver.
dnssec-monitor is OFF by default; enable opt-in monitoring every 15 minutes using the existing schedule. It records RAM-only authenticated DoT DNSSEC evidence and never authorizes WAN changes. Status, disable, and run are supported.
dnssec-plan performs an on-demand, read-only pool evaluation. It requires current scoped DNSSEC evidence, checks healthy survivors, and independently verifies a backup before printing an advisory. It does not switch WAN DNS.
probe is a read-only DNS response inspector. Main Menu IN option can save selected successful observations as policy checks with explicit confirmation.
Install and first run initialize missing config/settings.conf, config/checks.tsv and config/extra-providers.tsv without overwriting existing files.
Quick Setup checks for Entware bind-dig and offers to install it with permission if missing. A separate onboarding completion record is written only after successful setup (including Monitoring Only or deliberately inactive operation). Run dependencies to check/install dig separately.
Install creates a shared services-start hook for the independent WebUI. It does not enable cron, DNS monitoring, or automatic failover.
Main Menu toggles Automatic DNS Failover and offers a single context-sensitive DNS Policy Approval action (Approve when not valid, Revoke when valid); policy review and explicit confirmation remain required.
Unattended failover requires a persistent, operator-approved DNS policy.
Unexpected answer data/count is monitored as resolver-health failure. Automatic WAN switching still requires corroboration, a safe independently verified destination, and approved policy. An uncorroborated or universally stale DNS policy cannot authorize a switch.
On boot, startup re-registers cron and reconciles known WAN state without WAN writes.
Confirmed failed WAN endpoints may be temporarily excluded; known healthy original endpoints return after sustained successful checks.
Stable updates read GitHub main/version.txt and use version-pinned GitHub Release assets.
Development builds read dev/version.txt and use the raw dev script; SCRIPT_VERSTAG identifies same-version revisions.
Run develop or stable to fetch, validate, and switch to the corresponding channel. A switch to an older stable version asks for confirmation.
The chosen channel persists in the downloaded script's SCRIPT_BRANCH marker; subsequent updates stay on that channel.
Run amtmupdate status to check for a newer release; run amtmupdate update to install it.
amtmupdate check is the offline amtm capability probe; amtmupdate defaults to update.
Updates preserve configuration, enrollment, DNS, and recovery state; unsafe WAN ownership blocks updating.
HELP
    ;;
  *) _Fail_ "Unknown command: $1"; exit 2 ;;
esac
