# Network Routing, DNS, and DPI Mitigation Guide

A comprehensive operational guide for managing Linux package managers and repositories under Iranian internet restrictions, state-level Deep Packet Inspection (DPI), DNS poisoning, and National Intranet (شبکه ملی اطلاعات) routing policies.

---

## 1. Network Topography & Censorship Modes

When operating a Linux server or desktop inside Iran, outgoing traffic encounters three filtering layers:

```mermaid
flowchart LR
    A["Linux Host\n(APT / Pacman / DNF)"] --> B["Layer 1: Local Resolver / DNS Spoofing"]
    B --> C["Layer 2: Gateway DPI / SNI Inspection"]
    C --> D{"National Intranet / Gateway Status"}
    D -->|"International Disabled"| E["Domestic IXP Only (Tehran, Shiraz, Tabriz, Isfahan)"]
    D -->|"International Active"| F["Global Internet (Upstream Sanctions & Filtering)"]
```

### 1.1. Symptoms & Failure Modes

| Anomaly | Cause | Impact on APT / Distro Tools |
| :--- | :--- | :--- |
| **DNS Spoofing (10.10.34.34 / Bogus NXDOMAIN)** | Iranian ISP DNS injection | Mirror hostnames resolve to localhost or government warning page |
| **Silent SYN Drop (Packet Blackholing)** | International gateway cut off | `apt update` hangs indefinitely waiting for TCP handshake |
| **Upstream 403 Forbidden** | Foreign Cloudflare / Akamai sanctions | Mirror blocks Iranian IP addresses |
| **TLS Handshake Reset (TCP RST)** | DPI resets connections with unapproved SNI | HTTPS download aborts midway with `Connection reset by peer` |

---

## 2. DNS Optimization for Package Repositories

If DNS queries fail or are poisoned, mirror hostnames like `archive.ubuntu.com` or `mirror.iranserver.com` cannot be resolved.

### 2.1. Recommended DNS Resolvers in Iran

#### A. Domestic Anti-Sanction & Direct Resolvers (Best for domestic + allowed sites)
- **Shecan (شکن)**:
  - Primary: `178.22.122.100`
  - Secondary: `185.51.200.2`
- **403.online**:
  - Primary: `10.202.10.202`
  - Secondary: `10.202.10.102`
- **Electro (الکترو)**:
  - Primary: `78.157.42.101`
  - Secondary: `78.157.42.100`
- **Radar Game (رادار)**:
  - Primary: `10.202.10.10`
  - Secondary: `10.202.10.11`

#### B. International Encrypted / Clean Resolvers (Best when VPN is active)
- **Cloudflare DNS**: `1.1.1.1`, `1.0.0.1`
- **Google DNS**: `8.8.8.8`, `8.8.4.4`
- **Quad9**: `9.9.9.9`

### 2.2. Setting Persistent Resolvers via systemd-resolved
```bash
sudo mkdir -p /etc/systemd/resolved.conf.d/
cat <<EOF | sudo tee /etc/systemd/resolved.conf.d/iran-dns.conf
[Resolve]
DNS=178.22.122.100 185.51.200.2 1.1.1.1
FallbackDNS=10.202.10.202 8.8.8.8
Domains=~.
EOF
sudo systemctl restart systemd-resolved
```

---

## 3. TCP Handshake & MTU Clamping

Under VPN tunnels (WireGuard, V2Ray, TUN interfaces) and certain domestic LTE/ADSL connections, large MTU packets fragment and cause silent stalls during large package index downloads.

### 3.1. Symptom:
`apt update` reaches `50% [Connecting to mirror...]` and freezes without transferring bytes.

### 3.2. Fix: TCP MSS Clamping
Run as root:
```bash
sudo iptables -t mangle -A POSTROUTING -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
```

To make permanent across reboots:
```bash
sudo apt-get install -y iptables-persistent
sudo netfilter-persistent save
```

---

## 4. Diagnostics & Testing Toolkit

To verify whether your system is on National Intranet or Global Internet:

```bash
# 1. Test domestic IXP reachability (Latency check to ArvanCloud / IUT)
curl -Iv --max-time 3 https://arvancloud.ir/dev/linux-repository/ubuntu/dists/resolute/Release

# 2. Test international reachability
curl -Iv --max-time 3 http://archive.ubuntu.com/ubuntu/dists/resolute/Release

# 3. Check IranMirrors status
iran-mirrors --status

# 4. Run real-time concurrent benchmark
iran-mirrors --bench
```

---

## 5. Summary of IranMirrors Resilience Features

1. **Zero-Stall Connection Timeouts**: Reduced from 120s to 3s (`Acquire::Connect-Timeout "3"`).
2. **Dynamic Dual-Tier Prioritization**: High-speed domestic mirrors are tried first; official mirrors serve as instant fallbacks.
3. **Blackout Awareness**: Automatically switches to domestic-only mode during international outages, preventing hanging processes.
