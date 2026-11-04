#!/usr/bin/env bash
# ==============================================================================
# IranMirrors.sh - Smart Dual-Tier Linux Mirror Manager & Resilience Engine
# ==============================================================================
# Designed for Iran's network conditions: seamlessly combines verified domestic
# mirrors with official repositories using APT's native mirror transport,
# adaptive priority failover, ultra-fast concurrent health probes, and dynamic
# pre-invoke hooks that instantly adapt during national intranet blackouts.
#
# Repository: https://github.com/RMNO21/Linux_Mirrors
# Author: Raman Tondro (RMNO21)
# License: GNU General Public License v3.0
# ==============================================================================

set -euo pipefail
IFS=$'\n\t'

VERSION="2.5.0"

# ----------------------------- ANSI Colors & Logging -----------------------------
if [[ -t 1 ]]; then
  RED=$'\033[0;31m'
  GRN=$'\033[0;32m'
  YLW=$'\033[0;33m'
  BLU=$'\033[0;34m'
  CYN=$'\033[0;36m'
  BOLD=$'\033[1m'
  DIM=$'\033[2m'
  RST=$'\033[0m'
else
  RED="" GRN="" YLW="" BLU="" CYN="" BOLD="" DIM="" RST=""
fi

log()    { printf "%s\n" "$*"; }
info()   { printf "%s[INFO]%s  %s\n" "$BLU" "$RST" "$*"; }
ok()     { printf "%s[OK]%s    %s\n" "$GRN" "$RST" "$*"; }
warn()   { printf "%s[WARN]%s  %s\n" "$YLW" "$RST" "$*"; }
err()    { printf "%s[ERR]%s   %s\n" "$RED" "$RST" "$*"; }
banner() {
  printf "%s%s" "$CYN" "$BOLD"
  cat <<'BANNER_EOF'
   ___                    __  __ _                              
  |_ _|_ __ __ _ _ __   |  \/  (_)_ __ _ __ ___  _ __ ___     
   | || '__/ _` | '_ \  | |\/| | | '__| '__/ _ \| '__/ __|    
   | || | | (_| | | | | | |  | | | |  | | | (_) | |  \__ \    
  |___|_|  \__,_|_| |_| |_|  |_|_|_|  |_|  \___/|_|  |___/    
BANNER_EOF
  printf "%s%sSmart Dual-Tier Linux Mirror & Resilience Manager (v%s)%s\n" "$RST" "$DIM" "$VERSION" "$RST"
  printf "%sOperating mode: Hybrid Failover (Domestic IXP + Official Repos)%s\n\n" "$DIM" "$RST"
}

# ----------------------------- Helper Functions -----------------------------
is_root() { [[ "${EUID:-$(id -u)}" -eq 0 ]]; }
need_root() {
  if ! is_root; then
    err "This action requires root privileges. Please run with sudo: sudo $0 $*"
    exit 1
  fi
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || { err "Missing required dependency: $1"; exit 1; }
}

ts_now() { date +"%Y%m%d-%H%M%S"; }
mkdirp() { mkdir -p "$1"; }

# ----------------------------- OS Detection -----------------------------
OS_ID=""
OS_LIKE=""
OS_NAME=""
OS_VERSION_ID=""
OS_VERSION_MAJOR=0
VERSION_CODENAME=""

detect_os() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID="${ID:-}"
    OS_LIKE="${ID_LIKE:-}"
    OS_NAME="${NAME:-}"
    OS_VERSION_ID="${VERSION_ID:-}"
    VERSION_CODENAME="${VERSION_CODENAME:-}"
    OS_VERSION_MAJOR="${OS_VERSION_ID%%.*}"
  else
    err "/etc/os-release not found. Unsupported Linux distribution."
    exit 1
  fi
  if [[ -z "$OS_VERSION_MAJOR" ]]; then
    OS_VERSION_MAJOR=0
  fi
}

is_debian_family() {
  [[ "$OS_ID" == "debian" || "$OS_ID" == "ubuntu" || "$OS_LIKE" == *"debian"* || "$OS_LIKE" == *"ubuntu"* ]]
}

is_rhel_family() {
  [[ "$OS_ID" == "centos" || "$OS_ID" == "rhel" || "$OS_ID" == "rocky" || "$OS_ID" == "almalinux" || "$OS_ID" == "fedora" || "$OS_LIKE" == *"rhel"* || "$OS_LIKE" == *"fedora"* ]]
}

is_arch_family() {
  [[ "$OS_ID" == "arch" || "$OS_ID" == "manjaro" || "$OS_LIKE" == *"arch"* ]]
}

get_ubuntu_deb822() {
  [[ "$OS_ID" == "ubuntu" && "$OS_VERSION_MAJOR" -ge 24 ]]
}

# ----------------------------- Backup & Restore -----------------------------
BACKUP_DIR="/var/backups/iran-mirrors"
LEGACY_BACKUP_DIR="/var/backups/mirrorgpt"
BACKUP_META="${BACKUP_DIR}/LAST_BACKUP"

ensure_backup_dir() {
  mkdirp "$BACKUP_DIR"
  if [[ ! -e "$LEGACY_BACKUP_DIR" ]]; then
    ln -s "$BACKUP_DIR" "$LEGACY_BACKUP_DIR" 2>/dev/null || true
  fi
}

backup_debian() {
  ensure_backup_dir
  local stamp; stamp="$(ts_now)"
  local dest="${BACKUP_DIR}/debian-apt-${stamp}"
  mkdirp "$dest"

  if [[ -d /etc/apt ]]; then
    cp -a /etc/apt/sources.list "$dest/" 2>/dev/null || true
    if [[ -d /etc/apt/sources.list.d ]]; then
      cp -a /etc/apt/sources.list.d "$dest/" 2>/dev/null || true
    fi
    if [[ -f /etc/apt/mirrors-primary.txt ]]; then
      cp -a /etc/apt/mirrors-primary.txt "$dest/" 2>/dev/null || true
    fi
    if [[ -f /etc/apt/mirrors-security.txt ]]; then
      cp -a /etc/apt/mirrors-security.txt "$dest/" 2>/dev/null || true
    fi
    ok "Backed up APT configuration to: $dest"
  else
    warn "/etc/apt not found."
  fi

  printf "%s\n" "$dest" >"$BACKUP_META"
}

restore_debian() {
  if [[ ! -r "$BACKUP_META" ]]; then
    err "No backup metadata found at $BACKUP_META"
    exit 1
  fi
  local src; src="$(cat "$BACKUP_META")"
  if [[ ! -d "$src" ]]; then
    err "Backup directory not found: $src"
    exit 1
  fi

  # Clean custom iran-mirrors & legacy files
  rm -f /etc/apt/sources.list.d/mirrorgpt.sources \
        /etc/apt/sources.list.d/iran-mirrors.sources \
        /etc/apt/mirrors-primary.txt \
        /etc/apt/mirrors-security.txt \
        /etc/apt/apt.conf.d/00iran-mirrors \
        /etc/apt/apt.conf.d/99iran-mirrors.conf 2>/dev/null || true

  if [[ -f "$src/sources.list" ]]; then
    cp -a "$src/sources.list" /etc/apt/sources.list
  else
    rm -f /etc/apt/sources.list 2>/dev/null || true
  fi

  if [[ -d "$src/sources.list.d" ]]; then
    rm -rf /etc/apt/sources.list.d
    cp -a "$src/sources.list.d" /etc/apt/
  fi

  ok "Restored APT sources from: $src"
  info "Run 'apt update' to refresh package cache."
}

backup_arch() {
  ensure_backup_dir
  local stamp; stamp="$(ts_now)"
  local dest="${BACKUP_DIR}/arch-pacman-${stamp}"
  mkdirp "$dest"

  if [[ -f /etc/pacman.d/mirrorlist ]]; then
    cp -a /etc/pacman.d/mirrorlist "$dest/"
    ok "Backed up Pacman mirrorlist to: $dest"
  fi
  printf "%s\n" "$dest" >"$BACKUP_META"
}

restore_arch() {
  if [[ ! -r "$BACKUP_META" ]]; then
    err "No backup metadata found at $BACKUP_META"
    exit 1
  fi
  local src; src="$(cat "$BACKUP_META")"
  if [[ ! -f "$src/mirrorlist" ]]; then
    err "Backup does not contain mirrorlist: $src"
    exit 1
  fi
  cp -a "$src/mirrorlist" /etc/pacman.d/mirrorlist
  ok "Restored Pacman mirrorlist from: $src"
  info "Run 'pacman -Syy' to refresh package cache."
}

backup_rhel() {
  ensure_backup_dir
  local stamp; stamp="$(ts_now)"
  local dest="${BACKUP_DIR}/rhel-repos-${stamp}"
  mkdirp "$dest"

  if [[ -d /etc/yum.repos.d ]]; then
    cp -a /etc/yum.repos.d "$dest/"
    ok "Backed up YUM/DNF repos to: $dest"
  fi
  printf "%s\n" "$dest" >"$BACKUP_META"
}

restore_rhel() {
  if [[ ! -r "$BACKUP_META" ]]; then
    err "No backup metadata found at $BACKUP_META"
    exit 1
  fi
  local src; src="$(cat "$BACKUP_META")"
  if [[ ! -d "$src/yum.repos.d" ]]; then
    err "Backup does not contain yum.repos.d: $src"
    exit 1
  fi
  rm -rf /etc/yum.repos.d
  cp -a "$src/yum.repos.d" /etc/
  ok "Restored YUM/DNF repositories from: $src"
  info "Run 'dnf makecache' to refresh metadata."
}

do_backup() {
  detect_os
  if is_debian_family; then
    backup_debian
  elif is_arch_family; then
    backup_arch
  elif is_rhel_family; then
    backup_rhel
  else
    err "Automatic backup not supported for $OS_ID"
    exit 1
  fi
}

do_restore() {
  need_root
  detect_os
  if is_debian_family; then
    restore_debian
  elif is_arch_family; then
    restore_arch
  elif is_rhel_family; then
    restore_rhel
  else
    err "Automatic restore not supported for $OS_ID"
    exit 1
  fi
}

# ----------------------------- Python Core Engine -----------------------------
run_python_engine() {
  python3 - "$@" <<'PYTHON_ENGINE_EOF'
import sys
import os
import json
import time
import socket
import ssl
import urllib.request
import concurrent.futures

CATALOG = {
    "ubuntu": {
        "official_archive": "http://archive.ubuntu.com/ubuntu",
        "official_security": "http://security.ubuntu.com/ubuntu",
        "iran": [
            ("IUT Mirror (Isfahan Univ)", "https://repo.iut.ac.ir/ubuntu"),
            ("Sindad Cloud", "https://ir.ubuntu.sindad.cloud/ubuntu"),
            ("MobinHost", "https://mirror.mobinhost.com/ubuntu"),
            ("IranServer", "https://mirror.iranserver.com/ubuntu"),
            ("LinuxMirrors.ir", "https://linuxmirrors.ir/ubuntu"),
            ("ArvanCloud", "https://arvancloud.ir/dev/linux-repository/ubuntu"),
            ("KimiaHost", "https://ubuntu-mirror.kimiahost.com/ubuntu"),
            ("Shatel Mirror", "https://mirror.shatel.ir/ubuntu"),
        ]
    },
    "debian": {
        "official_archive": "http://deb.debian.org/debian",
        "official_security": "https://security.debian.org/debian-security",
        "iran": [
            ("IUT Debian", "https://repo.iut.ac.ir/debian"),
            ("IranServer Debian", "https://mirror.iranserver.com/debian"),
            ("MobinHost Debian", "https://mirror.mobinhost.com/debian"),
            ("ArvanCloud Debian", "https://arvancloud.ir/dev/linux-repository/debian"),
            ("Shatel Debian", "https://mirror.shatel.ir/debian"),
        ]
    },
    "arch": {
        "official_archive": "https://geo.mirror.pkgbuild.com",
        "iran": [
            ("MobinHost Arch", "https://mirror.mobinhost.com/archlinux"),
            ("IranServer Arch", "https://mirror.iranserver.com/archlinux"),
            ("ArvanCloud Arch", "https://arvancloud.ir/dev/linux-repository/archlinux"),
            ("IUT Arch", "https://repo.iut.ac.ir/archlinux"),
        ]
    }
}

STATE_DIR = "/run/iran-mirrors"
STATE_FILE = os.path.join(STATE_DIR, "state.json")
CACHE_TTL = 300

def check_tcp(host, port, timeout=1.0):
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.settimeout(timeout)
        s.connect((host, port))
        s.close()
        return True
    except Exception:
        return False

def detect_network_state():
    global_targets = [("1.1.1.1", 53), ("8.8.8.8", 53), ("archive.ubuntu.com", 80)]
    iran_targets = [("arvancloud.ir", 443), ("mirror.iranserver.com", 443), ("repo.iut.ac.ir", 443)]

    for host, port in global_targets:
        if check_tcp(host, port, 0.8):
            return "GLOBAL_INTERNET"

    for host, port in iran_targets:
        if check_tcp(host, port, 1.0):
            return "NATIONAL_INTRANET"

    return "OFFLINE"

def get_cached_state():
    if not os.path.exists(STATE_FILE):
        return None
    try:
        with open(STATE_FILE, "r") as f:
            data = json.load(f)
        if time.time() - data.get("timestamp", 0) < CACHE_TTL:
            return data
    except Exception:
        pass
    return None

def save_state(data):
    try:
        os.makedirs(STATE_DIR, exist_ok=True)
        data["timestamp"] = time.time()
        with open(STATE_FILE, "w") as f:
            json.dump(data, f)
    except Exception:
        pass

def probe_mirror(name, base_url, probe_path, timeout=3.0):
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE

    url = f"{base_url.rstrip('/')}/{probe_path.lstrip('/')}"
    t0 = time.time()
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "IranMirrors/2.5 (Debian/Ubuntu)"})
        with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
            latency_ms = (time.time() - t0) * 1000
            date_hdr = resp.headers.get("Last-Modified") or resp.headers.get("Date") or "Live"
            return {
                "ok": True,
                "name": name,
                "url": base_url.rstrip("/"),
                "status": resp.status,
                "latency_ms": round(latency_ms, 1),
                "date": date_hdr
            }
    except Exception as e:
        latency_ms = (time.time() - t0) * 1000
        return {
            "ok": False,
            "name": name,
            "url": base_url.rstrip("/"),
            "status": str(e),
            "latency_ms": round(latency_ms, 1),
            "date": "Unreachable"
        }

def benchmark(distro, codename):
    dist_cat = CATALOG.get(distro, CATALOG["ubuntu"])
    probe_path = f"dists/{codename}/Release" if distro in ("ubuntu", "debian") else "core/os/x86_64/core.db"

    to_test = []
    if "official_archive" in dist_cat:
        to_test.append(("Official Archive", dist_cat["official_archive"]))
    if "official_security" in dist_cat:
        sec_probe = f"dists/{codename}-security/Release" if distro == "ubuntu" else probe_path
        to_test.append(("Official Security", dist_cat["official_security"]))
    for name, url in dist_cat.get("iran", []):
        to_test.append((name, url))

    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=12) as ex:
        futures = {ex.submit(probe_mirror, name, url, probe_path): (name, url) for name, url in to_test}
        for fut in concurrent.futures.as_completed(futures):
            results.append(fut.result())

    results.sort(key=lambda x: (not x["ok"], x["latency_ms"]))
    return results

def cmd_status(distro, codename):
    state = detect_network_state()
    cached = get_cached_state() or {}
    print(json.dumps({
        "network_state": state,
        "cached_state": cached.get("network_state", "none"),
        "cached_time": cached.get("timestamp", 0),
        "distro": distro,
        "codename": codename
    }))

def cmd_bench(distro, codename):
    results = benchmark(distro, codename)
    state = detect_network_state()
    print(json.dumps({
        "network_state": state,
        "results": results
    }))

def cmd_generate_lists(distro, codename, mode, out_primary, out_sec):
    bench_data = benchmark(distro, codename)
    state = detect_network_state()

    dist_cat = CATALOG.get(distro, CATALOG["ubuntu"])
    off_archive = dist_cat.get("official_archive", "http://archive.ubuntu.com/ubuntu")
    off_security = dist_cat.get("official_security", "http://security.ubuntu.com/ubuntu")

    healthy_iran = [r for r in bench_data if r["ok"] and r["url"] not in (off_archive, off_security)]
    top_iran = healthy_iran[:4]

    primary_lines = [
        f"# Generated by IranMirrors.sh (Mode: {mode.upper()}, Network: {state})",
        f"# Timestamp: {time.strftime('%Y-%m-%d %H:%M:%S UTC', time.gmtime())}"
    ]
    sec_lines = [
        f"# Generated by IranMirrors.sh Security Fallback (Mode: {mode.upper()}, Network: {state})",
        f"# Timestamp: {time.strftime('%Y-%m-%d %H:%M:%S UTC', time.gmtime())}"
    ]

    if mode == "iran" or state == "NATIONAL_INTRANET":
        for item in top_iran:
            primary_lines.append(f"{item['url']}/\tpriority:10")
            sec_lines.append(f"{item['url']}/\tpriority:10")
        primary_lines.append(f"# {off_archive}/\t(disabled in national intranet mode)")
        sec_lines.append(f"# {off_security}/\t(disabled in national intranet mode)")
    elif mode == "official":
        primary_lines.append(f"{off_archive}/\tpriority:10")
        sec_lines.append(f"{off_security}/\tpriority:10")
        for item in top_iran:
            primary_lines.append(f"# {item['url']}/")
            sec_lines.append(f"# {item['url']}/")
    else:
        # SMART HYBRID:
        # Primary: Domestic mirrors (Fast IXP) priority:10, Official Archive priority:20
        # Security: Official Security priority:10, Domestic priority:20
        for item in top_iran:
            primary_lines.append(f"{item['url']}/\tpriority:10")
        primary_lines.append(f"{off_archive}/\tpriority:20")

        sec_lines.append(f"{off_security}/\tpriority:10")
        for item in top_iran:
            sec_lines.append(f"{item['url']}/\tpriority:20")

    os.makedirs(os.path.dirname(out_primary), exist_ok=True)
    with open(out_primary, "w") as f:
        f.write("\n".join(primary_lines) + "\n")

    os.makedirs(os.path.dirname(out_sec), exist_ok=True)
    with open(out_sec, "w") as f:
        f.write("\n".join(sec_lines) + "\n")

    save_state({
        "network_state": state,
        "mode": mode,
        "top_iran": [i["url"] for i in top_iran]
    })
    print("SUCCESS")

def cmd_pre_invoke(distro, codename, out_primary, out_sec):
    cached = get_cached_state()
    current_state = detect_network_state()

    if cached and cached.get("network_state") == current_state:
        sys.exit(0)

    mode = cached.get("mode", "hybrid") if cached else "hybrid"
    cmd_generate_lists(distro, codename, mode, out_primary, out_sec)

if __name__ == "__main__":
    action = sys.argv[1] if len(sys.argv) > 1 else "status"
    distro = sys.argv[2] if len(sys.argv) > 2 else "ubuntu"
    codename = sys.argv[3] if len(sys.argv) > 3 else "noble"

    if action == "status":
        cmd_status(distro, codename)
    elif action == "bench":
        cmd_bench(distro, codename)
    elif action == "generate":
        mode = sys.argv[4] if len(sys.argv) > 4 else "hybrid"
        out_p = sys.argv[5] if len(sys.argv) > 5 else "/etc/apt/mirrors-primary.txt"
        out_s = sys.argv[6] if len(sys.argv) > 6 else "/etc/apt/mirrors-security.txt"
        cmd_generate_lists(distro, codename, mode, out_p, out_s)
    elif action == "pre_invoke":
        out_p = sys.argv[4] if len(sys.argv) > 4 else "/etc/apt/mirrors-primary.txt"
        out_s = sys.argv[6] if len(sys.argv) > 5 else "/etc/apt/mirrors-security.txt"
        cmd_pre_invoke(distro, codename, out_p, out_s)
PYTHON_ENGINE_EOF
}

# ----------------------------- APT Configuration Writers -----------------------------
PRIMARY_MIRRORLIST="/etc/apt/mirrors-primary.txt"
SECURITY_MIRRORLIST="/etc/apt/mirrors-security.txt"
APT_OPTIMIZE_CONF="/etc/apt/apt.conf.d/99iran-mirrors.conf"
APT_HOOK_CONF="/etc/apt/apt.conf.d/00iran-mirrors"

write_apt_optimizations() {
  cat >"$APT_OPTIMIZE_CONF" <<'EOF'
// Configured by IranMirrors.sh - Optimized for resilient connections under Iran ISP conditions
// Reduces connect timeout from 120s down to 3s for instantaneous mirror failover
Acquire::Connect-Timeout "3";
Acquire::http::Timeout "12";
Acquire::https::Timeout "12";
Acquire::Retries "2";
Acquire::Queue-Mode "host";
EOF
  ok "Wrote APT failover & timeout tuning to $APT_OPTIMIZE_CONF"
}

write_apt_hook() {
  cat >"$APT_HOOK_CONF" <<'EOF'
// Dynamic Pre-Invoke hook installed by IranMirrors.sh
// Performs instant micro-check (<50ms) to ensure optimal mirror priority before updates
APT::Update::Pre-Invoke {"/usr/local/bin/iran-mirrors --pre-invoke 2>/dev/null || true";};
EOF
  ok "Installed dynamic APT pre-invoke hook to $APT_HOOK_CONF"
}

write_apt_sources_deb822() {
  local codename="$1"
  local target_sources="/etc/apt/sources.list.d/ubuntu.sources"

  if [[ -f /etc/apt/sources.list ]] && grep -qE '^\s*deb\s+' /etc/apt/sources.list; then
    mv /etc/apt/sources.list "/etc/apt/sources.list.bak.$(ts_now)" 2>/dev/null || true
    echo "# Legacy sources moved to /etc/apt/sources.list.d/ubuntu.sources by IranMirrors" > /etc/apt/sources.list
  fi

  if [[ -f "$target_sources" && ! -f "${target_sources}.iranmirrors.orig" ]]; then
    cp -a "$target_sources" "${target_sources}.iranmirrors.orig"
  fi

  cat >"$target_sources" <<EOF
## Configured by IranMirrors.sh - Dual-Tier Hybrid Architecture
## Uses native APT mirror transport with automatic failover between Domestic IXP and Official mirrors.
Types: deb
URIs: mirror+file:${PRIMARY_MIRRORLIST}
Suites: ${codename} ${codename}-updates ${codename}-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: mirror+file:${SECURITY_MIRRORLIST}
Suites: ${codename}-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF

  ok "Configured modern Deb822 sources at $target_sources"
}

write_apt_sources_classic() {
  local distro="$1"
  local codename="$2"
  local target="/etc/apt/sources.list"

  if [[ -f "$target" && ! -f "${target}.iranmirrors.orig" ]]; then
    cp -a "$target" "${target}.iranmirrors.orig"
  fi

  if [[ "$distro" == "ubuntu" ]]; then
    cat >"$target" <<EOF
# Configured by IranMirrors.sh - Dual-Tier Hybrid Architecture
deb mirror+file:${PRIMARY_MIRRORLIST} ${codename} main restricted universe multiverse
deb mirror+file:${PRIMARY_MIRRORLIST} ${codename}-updates main restricted universe multiverse
deb mirror+file:${PRIMARY_MIRRORLIST} ${codename}-backports main restricted universe multiverse
deb mirror+file:${SECURITY_MIRRORLIST} ${codename}-security main restricted universe multiverse
EOF
  else
    cat >"$target" <<EOF
# Configured by IranMirrors.sh - Dual-Tier Hybrid Architecture
deb mirror+file:${PRIMARY_MIRRORLIST} ${codename} main contrib non-free non-free-firmware
deb mirror+file:${PRIMARY_MIRRORLIST} ${codename}-updates main contrib non-free non-free-firmware
deb mirror+file:${SECURITY_MIRRORLIST} ${codename}-security main contrib non-free non-free-firmware
EOF
  fi

  ok "Configured classic APT sources at $target"
}

# ----------------------------- Arch Linux Configuration -----------------------------
apply_arch_mirrors() {
  local mode="$1"
  local f="/etc/pacman.d/mirrorlist"
  if [[ -f "$f" && ! -f "${f}.iranmirrors.orig" ]]; then
    cp -a "$f" "${f}.iranmirrors.orig"
  fi

  local json_out
  json_out="$(run_python_engine bench arch rolling)"
  local state
  state="$(jq -r '.network_state' <<<"$json_out" 2>/dev/null || echo "GLOBAL_INTERNET")"

  info "Applying Arch Linux mirrorlist (Network: $state, Mode: $mode)..."

  {
    echo "# Configured by IranMirrors.sh on $(date -Is)"
    echo "# Mode: $mode | Network: $state"
    echo ""
    echo "Server = https://mirror.mobinhost.com/archlinux/\$repo/os/\$arch"
    echo "Server = https://mirror.iranserver.com/archlinux/\$repo/os/\$arch"
    echo "Server = https://arvancloud.ir/dev/linux-repository/archlinux/\$repo/os/\$arch"
    echo "Server = https://repo.iut.ac.ir/archlinux/\$repo/os/\$arch"
    if [[ "$mode" != "iran" && "$state" != "NATIONAL_INTRANET" ]]; then
      echo "Server = https://geo.mirror.pkgbuild.com/\$repo/os/\$arch"
    fi
  } >"$f"

  ok "Updated $f"
}

# ----------------------------- High-Level Actions -----------------------------
show_status() {
  detect_os
  info "Inspecting network connectivity and active repository configuration..."
  printf "\n"

  local status_json
  status_json="$(run_python_engine status "$OS_ID" "$VERSION_CODENAME")"
  local net_state
  net_state="$(jq -r '.network_state' <<<"$status_json" 2>/dev/null || echo "UNKNOWN")"

  printf "  • %sDistribution:%s      %s (%s)\n" "$BOLD" "$RST" "$OS_NAME" "$VERSION_CODENAME"
  if [[ "$net_state" == "GLOBAL_INTERNET" ]]; then
    printf "  • %sNetwork Mode:%s     %s[✓] GLOBAL INTERNET%s (International connection active)\n" "$BOLD" "$RST" "$GRN" "$RST"
  elif [[ "$net_state" == "NATIONAL_INTRANET" ]]; then
    printf "  • %sNetwork Mode:%s     %s[!] NATIONAL INTRANET%s (International blocked, Iranian IXP active)\n" "$BOLD" "$RST" "$YLW" "$RST"
  else
    printf "  • %sNetwork Mode:%s     %s[✗] OFFLINE%s (No active route)\n" "$BOLD" "$RST" "$RED" "$RST"
  fi

  if is_debian_family; then
    printf "  • %sAPT Sources:%s       " "$BOLD" "$RST"
    if [[ -f "$PRIMARY_MIRRORLIST" ]]; then
      printf "%sDual-Tier IranMirrors Active%s\n" "$GRN" "$RST"
      printf "\n%sActive Primary Mirrorlist (%s):%s\n" "$CYN" "$PRIMARY_MIRRORLIST" "$RST"
      sed -e 's/^/    /' "$PRIMARY_MIRRORLIST"
    else
      printf "%sStandard System Sources%s\n" "$YLW" "$RST"
    fi

    printf "\n  • %sAPT Timeouts:%s      " "$BOLD" "$RST"
    if [[ -f "$APT_OPTIMIZE_CONF" ]]; then
      printf "%sOptimized (3s connect failover)%s\n" "$GRN" "$RST"
    else
      printf "%sDefault (120s)%s\n" "$DIM" "$RST"
    fi

    printf "  • %sPre-Invoke Hook:%s   " "$BOLD" "$RST"
    if [[ -f "$APT_HOOK_CONF" ]]; then
      printf "%sInstalled & Active%s\n" "$GRN" "$RST"
    else
      printf "%sNot installed%s\n" "$DIM" "$RST"
    fi
  fi
  printf "\n"
}

run_benchmark() {
  detect_os
  info "Benchmarking all verified mirrors for $OS_ID ($VERSION_CODENAME) concurrently..."
  printf "\n"

  local bench_json
  bench_json="$(run_python_engine bench "$OS_ID" "$VERSION_CODENAME")"
  local net_state
  net_state="$(jq -r '.network_state' <<<"$bench_json" 2>/dev/null || echo "UNKNOWN")"

  printf "%s=================================================================================================%s\n" "$DIM" "$RST"
  printf " %-4s | %-24s | %-12s | %-10s | %-36s\n" "STAT" "MIRROR PROVIDER" "LATENCY" "HTTP CODE" "BASE URL"
  printf "%s=================================================================================================%s\n" "$DIM" "$RST"

  local items
  items="$(jq -c '.results[]' <<<"$bench_json" 2>/dev/null || true)"
  while IFS= read -r item; do
    [[ -z "$item" ]] && continue
    local ok name lat code url
    ok="$(jq -r '.ok' <<<"$item")"
    name="$(jq -r '.name' <<<"$item")"
    lat="$(jq -r '.latency_ms' <<<"$item")"
    code="$(jq -r '.status' <<<"$item")"
    url="$(jq -r '.url' <<<"$item")"

    if [[ "$ok" == "true" ]]; then
      printf " %s[✓]%s  | %-24s | %8.1f ms | %-10s | %-36s\n" "$GRN" "$RST" "${name:0:24}" "$lat" "$code" "${url:0:36}"
    else
      printf " %s[✗]%s  | %-24s | %8.1f ms | %-10s | %-36s\n" "$RED" "$RST" "${name:0:24}" "$lat" "ERR" "${url:0:36}"
    fi
  done <<<"$items"
  printf "%s=================================================================================================%s\n" "$DIM" "$RST"
  printf "Current Network State: %s%s%s\n\n" "$BOLD" "$net_state" "$RST"
}

apply_configuration() {
  local mode="${1:-hybrid}"
  need_root
  detect_os

  info "Creating safety backup before applying changes..."
  do_backup

  info "Running concurrent benchmark and building dual-tier mirror lists..."
  run_python_engine generate "$OS_ID" "$VERSION_CODENAME" "$mode" "$PRIMARY_MIRRORLIST" "$SECURITY_MIRRORLIST"

  if is_debian_family; then
    write_apt_optimizations
    write_apt_hook

    if [[ "$OS_ID" == "ubuntu" ]] && get_ubuntu_deb822; then
      write_apt_sources_deb822 "$VERSION_CODENAME"
    else
      write_apt_sources_classic "$OS_ID" "$VERSION_CODENAME"
    fi
    ok "Successfully applied Dual-Tier configuration in mode '$mode'!"
    info "Running 'apt update' test..."
    apt-get update
    ok "Repository update completed successfully!"
  elif is_arch_family; then
    apply_arch_mirrors "$mode"
    ok "Arch Linux mirrorlist updated!"
    info "Run 'pacman -Syy' to sync packages."
  elif is_rhel_family; then
    warn "Fedora/RHEL mirror auto-configuration: manual review of /etc/yum.repos.d recommended."
  fi
}

install_system_bin() {
  need_root
  local script_path
  script_path="$(realpath "$0")"
  local target_bin="/usr/local/bin/iran-mirrors"

  mkdirp "/usr/local/bin"
  cp -f "$script_path" "$target_bin"
  chmod +x "$target_bin"
  ok "Installed executable command: $target_bin"

  write_apt_optimizations
  write_apt_hook
  ok "System-wide integration complete. You can now run 'iran-mirrors' anytime."
}

# ----------------------------- CLI Argument Parser -----------------------------
usage() {
  cat <<EOF
Usage: $0 [OPTIONS]

Options:
  --auto                 Auto-detect OS, benchmark mirrors, and apply optimal Dual-Tier Hybrid mode.
  --mode <MODE>          Specify operating mode:
                           • hybrid   (Default) Domestic IXP mirrors for fast downloads + Official fallback.
                           • official Only official global repositories.
                           • iran     Only Iranian domestic mirrors (strict national intranet mode).
  --status               Show current network state (Global vs National Intranet), active mirrors & timeouts.
  --bench, --test        Concurrently benchmark all verified mirrors and display a ranked latency table.
  --install              Install '$0' as '/usr/local/bin/iran-mirrors' with APT hooks & failover tuning.
  --install-hook         Install the dynamic Pre-Invoke APT hook.
  --restore              Restore original system sources from the latest backup.
  --backup               Create a manual timestamped backup of current repository configuration.
  --pre-invoke           Internal micro-hook called by APT before 'apt update' (<50ms).
  -h, --help             Show this help message.
  -v, --version          Show version.

Examples:
  sudo $0 --auto
  sudo $0 --mode hybrid
  $0 --bench
  $0 --status
  sudo $0 --restore
EOF
}

interactive_menu() {
  banner
  detect_os
  cat <<EOF
Current System: $OS_NAME ($VERSION_CODENAME)

Select an action:
  1) [Recommended] Auto-configure Smart Dual-Tier Hybrid Mode
  2) Force Pure Domestic Mode (Strict National Intranet)
  3) Benchmark all mirrors & test latency
  4) Show current network & mirror status
  5) Install system-wide CLI command (/usr/local/bin/iran-mirrors)
  6) Restore original system repository configuration
  7) Exit

EOF
  read -rp "Enter choice [1-7]: " choice
  case "$choice" in
    1) apply_configuration "hybrid" ;;
    2) apply_configuration "iran" ;;
    3) run_benchmark ;;
    4) show_status ;;
    5) install_system_bin ;;
    6) do_restore ;;
    7) exit 0 ;;
    *) err "Invalid option: $choice"; exit 1 ;;
  esac
}

main() {
  need_cmd curl
  need_cmd python3

  if [[ $# -eq 0 ]]; then
    interactive_menu
    exit 0
  fi

  local mode="hybrid"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --auto)
        banner
        apply_configuration "hybrid"
        exit 0
        ;;
      --mode)
        shift
        mode="${1:-hybrid}"
        banner
        apply_configuration "$mode"
        exit 0
        ;;
      --bench|--test)
        banner
        run_benchmark
        exit 0
        ;;
      --status)
        banner
        show_status
        exit 0
        ;;
      --install)
        banner
        install_system_bin
        exit 0
        ;;
      --install-hook)
        need_root
        write_apt_hook
        write_apt_optimizations
        exit 0
        ;;
      --restore)
        banner
        do_restore
        exit 0
        ;;
      --backup)
        banner
        do_backup
        exit 0
        ;;
      --pre-invoke)
        detect_os
        run_python_engine pre_invoke "$OS_ID" "$VERSION_CODENAME" "$PRIMARY_MIRRORLIST" "$SECURITY_MIRRORLIST"
        exit 0
        ;;
      -v|--version)
        echo "IranMirrors version $VERSION"
        exit 0
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        err "Unknown option: $1"
        usage
        exit 1
        ;;
    esac
  done
}

main "$@"
