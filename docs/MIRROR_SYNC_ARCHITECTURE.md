# Dual-Tier Mirror Sync & Failover Architecture

An in-depth technical analysis and specification of **IranMirrors 2.5**, designed for Linux systems operating under restricted connectivity, international packet filtering, and National Intranet (اینترنت ملی) blackouts.

---

## 1. Executive Problem Statement

Linux distributions depend on remote package repositories for critical security updates, kernel releases, and application installations. In Iran, network operations face two opposing challenges:

1. **National Intranet Mode (شبکه ملی اطلاعات / قطع اینترنت بین‌الملل)**:
   - Access to international IP addresses is severed or blackholed.
   - Traditional package manager configurations targeting official upstream mirrors (e.g., `archive.ubuntu.com`, `deb.debian.org`, `geo.mirror.pkgbuild.com`) experience dropped TCP SYN packets.
   - Under standard APT settings (`Acquire::Connect-Timeout` default: 30–120s), `apt update` hangs for 2 to 5 minutes per repository before timing out and aborting.
   - Domestic Iranian mirrors hosted on the National Information Network (NIN / IXP) remain fully routable.

2. **Standard / Global Internet Mode (اینترنت عادی یا استفاده از VPN)**:
   - Domestic mirrors can suffer from synchronization lag (sometimes days or weeks behind upstream), incomplete architectures, or missing zero-day security packages.
   - Official upstream mirrors provide 100% authoritative packages and immediate CVE security errata.
   - If a system is hard-coded strictly to domestic mirrors, users miss critical updates or encounter broken packages during normal connectivity.

**The Solution**: An intelligent, zero-overhead **Dual-Tier Hybrid Architecture** combining native APT transport failover with dynamic pre-invoke network state detection.

---

## 2. Architectural Design

```mermaid
flowchart TD
    A["User triggers 'apt update'"] --> B["Pre-Invoke Micro-Hook (/usr/local/bin/iran-mirrors --pre-invoke)"]
    B --> C{"Check Cache (/run/iran-mirrors/state.json)"}
    C -->|"Valid (< 300s)"| E["Maintain Mirror Priorities"]
    C -->|"Expired / Initial"| D["Asynchronous TCP Handshake Probe (< 150ms)"]
    D -->|"International Open"| F["Mode: GLOBAL_INTERNET\n• Tier 1: Fastest Domestic (priority: 10)\n• Tier 2: Official Global Archive (priority: 20)\n• Security Tier 1: Canonical Security (priority: 10)"]
    D -->|"International Blocked"| G["Mode: NATIONAL_INTRANET\n• Tier 1: Active Domestic IXP (priority: 10)\n• Upstream foreign mirrors disabled\n• Zero timeout penalty"]
    F --> H["APT Transport Mirror Engine (apt-transport-mirror)"]
    G --> H
    E --> H
    H --> I["Package Index Acquisition Complete"]
```

---

## 3. Core Technical Mechanisms

### 3.1. Native APT `mirror+file:` Transport & Priority Metadata
Since APT 1.6, Debian and Ubuntu feature native support for priority-based mirror acquisition via `apt-transport-mirror(1)`.

Inside `/etc/apt/mirrors-primary.txt`:
```tsv
https://mirror.mobinhost.com/ubuntu/	priority:10
https://repo.iut.ac.ir/ubuntu/	priority:12
https://ir.ubuntu.sindad.cloud/ubuntu/	priority:14
http://archive.ubuntu.com/ubuntu/	priority:20
```

Inside `/etc/apt/mirrors-security.txt`:
```tsv
http://security.ubuntu.com/ubuntu/	priority:10
https://mirror.mobinhost.com/ubuntu/	priority:20
https://repo.iut.ac.ir/ubuntu/	priority:20
```

#### Protocol Behavior:
- APT sorts mirrors by lowest integer priority value.
- Priority `10` is contacted first.
- If the HTTP request fails, returns 404, or the TCP connection fails within the timeout threshold, APT **automatically falls back to priority 20** without aborting the transaction.

### 3.2. Failover Timeout Tuning (`99iran-mirrors.conf`)
By default, APT waits up to 120 seconds before giving up on an unresponsive host. Under state-level packet drops, this paralyzes the system. IranMirrors deploys `/etc/apt/apt.conf.d/99iran-mirrors.conf`:

```apt
// IranMirrors Optimized Failover Parameters
Acquire::Connect-Timeout "3";
Acquire::http::Timeout "12";
Acquire::https::Timeout "12";
Acquire::Retries "2";
Acquire::Queue-Mode "host";
```

- **`Acquire::Connect-Timeout "3"`**: If an international mirror is unreachable, failover to the next mirror occurs in 3 seconds instead of 120 seconds.
- **`Acquire::Queue-Mode "host"`**: Groups connection requests per host, maximizing parallel pipeline efficiency over high-jitter networks.

---

## 4. Sequence Diagram: Fallback Execution

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant APT as APT Package Manager
    participant Hook as IranMirrors Hook
    participant Domestic as Iranian Domestic Mirror (IXP)
    participant Official as Canonical / Debian Upstream

    User->>APT: apt-get update
    APT->>Hook: APT::Update::Pre-Invoke
    Hook->>Hook: Read /run/iran-mirrors/state.json (Cached < 5m)
    Hook-->>APT: Continue
    APT->>Domestic: Fetch resolute/main InRelease (priority 10)
    alt Domestic Mirror Online
        Domestic-->>APT: 200 OK (Blazing Fast / Low Latency)
    else Domestic Mirror Timeout or 404
        Domestic-->>APT: Connection Timeout (3s)
        APT->>Official: Fallback to Upstream (priority 20)
        Official-->>APT: 200 OK
    end
    APT->>Official: Fetch resolute-security (Security Tier 1)
    alt Global Internet Available
        Official-->>APT: 200 OK (Zero-day security errata)
    else National Intranet Blackout
        Official-->>APT: Dropped SYN (3s timeout)
        APT->>Domestic: Security Fallback to Domestic (Security Tier 2)
        Domestic-->>APT: 200 OK
    end
    APT-->>User: Package lists updated successfully
```

---

## 5. Cross-Distribution Implementation Matrix

| Distribution | Source Format | Primary Engine | Fallback Method |
| :--- | :--- | :--- | :--- |
| **Ubuntu 24.04 / 26.04+** | Deb822 (`.sources`) | `mirror+file:` | Native Priority Metadata (`priority:N`) |
| **Ubuntu 20.04 / 22.04** | Classic (`sources.list`) | `mirror+file:` | Native Priority Metadata (`priority:N`) |
| **Debian 11 / 12 / 13** | Classic / Deb822 | `mirror+file:` | Native Priority Metadata (`priority:N`) |
| **Arch Linux / Manjaro** | `pacman.d/mirrorlist` | Ranked pacman mirrorlist | Top-down sequential failover + pacman timeout |
| **Fedora / RHEL / Alma** | `.repo` files | `baseurl` + `mirrorlist` | `fastestmirror=1` + aggressive timeout |
