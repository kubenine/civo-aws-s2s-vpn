# Civo ↔ AWS Site-to-Site VPN Architecture

Route-based IPsec VPN between **Civo** and **AWS VPC** with dual-tunnel redundancy.

## Demo Goal

> **Any VM in CIVO can ping ANY VM in AWS** (and vice versa)

The strongSwan VM acts as the VPN gateway for the entire Civo subnet. All Civo VMs route through it to reach AWS; all AWS EC2 instances can reach any Civo VM via the tunnel.

```mermaid
flowchart LR
    subgraph Civo["CIVO 192.168.1.0/24"]
        C[Any VM]
    end

    subgraph AWS["AWS 10.10.0.0/16"]
        A[Any EC2]
    end

    C <-->|"ping ✓"| A
```

---

## High-Level Overview

```mermaid
flowchart TB
    subgraph Civo["CIVO CLOUD — 192.168.1.0/24"]
        VM1["Civo VM 1<br/>192.168.1.x"]
        VM2["Civo VM 2<br/>192.168.1.x"]
        VMN["Civo VM N<br/>..."]
        strongSwan["strongSwan VM<br/>VPN Gateway<br/>• Tunnel1/2 (VTI)<br/>• IP forwarding + SNAT"]
    end

    subgraph AWS["AWS (us-east-1) — 10.10.0.0/16"]
        VGW["Virtual Private Gateway (VGW)"]
        EC2A["EC2 Instance A<br/>10.10.x.x"]
        EC2B["EC2 Instance B<br/>10.10.x.x"]
        EC2N["EC2 Instance N<br/>..."]
    end

    VM1 & VM2 & VMN -->|"ping / any traffic"| strongSwan
    strongSwan <-->|"IPsec (IKEv2 + ESP)<br/>UDP 500/4500"| VGW
    VGW --> EC2A & EC2B & EC2N
```

---

## Tunnel Redundancy (Dual Tunnels)

Both tunnels are active simultaneously. Metric-based routing prefers Tunnel1 (100) over Tunnel2 (200) for failover.

```mermaid
flowchart LR
    subgraph CivoVM["CIVO strongSwan VM"]
        T1["Tunnel1 (VTI)<br/>metric 100"]
        T2["Tunnel2 (VTI)<br/>metric 200"]
    end

    subgraph AWSVGW["AWS VGW"]
        E1["Tunnel 1 endpoint"]
        E2["Tunnel 2 endpoint"]
    end

    T1 <-->|"IPsec Tunnel 1<br/>169.254.x.x/30"| E1
    T2 <-->|"IPsec Tunnel 2<br/>169.254.x.x/30"| E2
```

---

## Data Flow — Any Civo VM ↔ Any AWS VM

```mermaid
sequenceDiagram
    participant CivoVM as Any Civo VM<br/>(192.168.1.x)
    participant Gateway as strongSwan<br/>VPN Gateway
    participant AWSVM as Any AWS EC2<br/>(10.10.x.x)

    Note over CivoVM,AWSVM: Civo → AWS (e.g. ping from Civo VM)
    CivoVM->>Gateway: ping 10.10.x.x
    Note over Gateway: Route 10.10/16 → Tunnel1/2<br/>SNAT for other Civo VMs
    Gateway->>AWSVM: ESP (encrypted) via tunnel
    AWSVM-->>Gateway: ICMP reply
    Gateway-->>CivoVM: reply

    Note over CivoVM,AWSVM: AWS → Civo (e.g. ping from EC2)
    AWSVM->>Gateway: ping 192.168.1.x (via tunnel)
    Gateway->>CivoVM: forward to Civo subnet
    CivoVM-->>Gateway: ICMP reply
    Gateway-->>AWSVM: reply via tunnel
```

---

## Components

| Component | Location | Purpose |
|-----------|----------|---------|
| **strongSwan VM** | Civo | VPN gateway; IPsec endpoint, forwards traffic for all Civo VMs to/from AWS |
| **Terraform** | Local | Provisions AWS VGW, CGW, VPN connection, route propagation, security group |
| **Strongswan-script.sh** | Civo VM | One-time setup: install strongSwan, configure tunnels, iptables, SNAT |

---

## Demo Verification

```bash
# From any Civo VM:
ping -c4 <aws-ec2-private-ip>

# From any AWS EC2:
ping -c4 <civo-vm-private-ip>
```

---

## CIDR Summary

| Network | CIDR | Notes |
|---------|------|-------|
| Civo default network | 192.168.1.0/24 | Left subnet (leftsubnet) |
| AWS VPC | 10.10.0.0/16 | Right subnet (rightsubnet) |
| Tunnel inside IPs | 169.254.x.x/30 | Per-tunnel CGW/VGW inside addresses |

---

## Provisioning Flow

```mermaid
flowchart LR
    A["1. Create Civo VM<br/>(public IP)"] --> B["2. Run Terraform<br/>terraform-s2s"]
    B --> C["3. Get tunnel IPs + PSKs<br/>terraform output"]
    C --> D["4. Run Strongswan-script.sh<br/>Configure strongSwan on Civo VM"]
    D --> E["5. Demo: ping any-to-any<br/>Civo VM ↔ AWS EC2"]

    style A fill:#e1f5fe
    style E fill:#c8e6c9
```
