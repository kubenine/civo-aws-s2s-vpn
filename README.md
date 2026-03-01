# Civo ↔ AWS Site-to-Site VPN

Route-based IPsec VPN between a **Civo VM** (strongSwan) and an **AWS VPC**.

## Architecture

```
┌──────────────────────┐                      ┌─────────────────────┐
│    Civo Network       │                      │      AWS VPC        │
│   192.168.1.0/24     │◄──── IPsec VPN ─────►│   10.10.0.0/16      │
│                      │  (IKEv2, static       │                     │
│  strongSwan VM       │   routes, 2 tunnels)  │  Virtual Private    │
│  (public IP)         │                       │  Gateway (VGW)      │
└──────────────────────┘                       └─────────────────────┘
```

Two tunnels are established for redundancy. Both are active simultaneously with separate VTI interfaces (`Tunnel1`, `Tunnel2`) and metric-based failover.

## What's in this repo

| Path | Purpose |
|------|---------|
| `Strongswan-script.sh` | Configures strongSwan on the Civo VM — run it on the VM |
| `terraform-s2s/` | Terraform — provisions the AWS side (VGW, CGW, VPN connection, routes, SG rule) |

## Quick start

### Step 0: Create the Civo VM first

You need the Civo VM's **public IP** before running Terraform, because it becomes the Customer Gateway IP.

```bash
civo instance create strongswan-vpn \
  --size g4s.small \
  --diskimage ubuntu-jammy \
  --network default \
  --firewall <firewall-with-udp-500-4500-open> \
  --sshkey <your-key> \
  --publicip create \
  --wait
```

Note the public IP from the output.

### Step 1: AWS side (Terraform)

Pick the right directory for your AWS account/region. Each directory creates:
- A Virtual Private Gateway (VGW) and attaches it to the VPC
- A Customer Gateway (CGW) with the Civo VM's public IP
- A VPN connection with static routing
- Route propagation on the target subnet's route table
- A security group rule allowing ICMP from the Civo subnet

```bash
cd terraform-s2s
```

Copy the example vars file and fill in your values:

```bash
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars — set your VPC ID, route table ID, Civo VM public IP, etc.
```

```bash
terraform init
terraform plan
terraform apply
```

Get tunnel addresses and PSKs:

```bash
terraform output                              # addresses (plaintext)
terraform output -json | python3 -c "
import sys, json; d=json.load(sys.stdin)
print('T1_PSK:', d['tunnel1_preshared_key']['value'])
print('T2_PSK:', d['tunnel2_preshared_key']['value'])
"
```

### Step 2: Civo side (strongSwan script)

Copy `Strongswan-script.sh` to the Civo VM and fill in the variables at the top:

```bash
scp Strongswan-script.sh civo@<PUBLIC_IP>:/tmp/setup.sh
ssh civo@<PUBLIC_IP>
```

Edit the variables section (top of the script):

```bash
PUBLIC_IP="<civo-vm-public-ip>"   # must match the Customer Gateway IP in Terraform
LOCAL_SUBNET="192.168.1.0/24"     # Civo network CIDR
AWS_CIDR="10.10.0.0/16"           # AWS VPC CIDR

AWS_T1_PUBLIC="<tunnel1_address from terraform output>"
AWS_T2_PUBLIC="<tunnel2_address from terraform output>"
AWS_T1_PSK="<tunnel1_preshared_key from terraform output>"
AWS_T2_PSK="<tunnel2_preshared_key from terraform output>"

T1_LOCAL_IP="<tunnel1_cgw_inside_address>/30"
T1_REMOTE_IP="<tunnel1_vgw_inside_address>/30"
T2_LOCAL_IP="<tunnel2_cgw_inside_address>/30"
T2_REMOTE_IP="<tunnel2_vgw_inside_address>/30"
```

Then run:

```bash
sudo bash /tmp/setup.sh
```

### Step 3: Add routes on other Civo VMs

Civo does not support adding entries to the VPC route table, so each VM that needs to reach AWS must have a host-level route pointing to the strongSwan VM as the gateway.

**One-time (lost on reboot):**
```bash
sudo ip route add <AWS_CIDR> via <STRONGSWAN_VM_PRIVATE_IP>
# e.g. sudo ip route add 10.10.0.0/16 via 192.168.1.16
```

**Persistent (Ubuntu / Netplan):**

Add a `routes` block under the relevant interface in `/etc/netplan/50-cloud-init.yaml` (or whichever file configures your interface):

```yaml
network:
  version: 2
  ethernets:
    enp1s0:
      routes:
        - to: 10.10.0.0/16
          via: 192.168.1.16   # strongSwan VM private IP
```

Then apply:
```bash
sudo netplan apply
```

> The strongSwan VM itself does **not** need this — it routes traffic via the VTI tunnel interfaces automatically.

### Step 4: Verify

```bash
# On the Civo VM:
sudo ipsec statusall          # both tunnels should show ESTABLISHED + INSTALLED
ip route show                 # should have routes for AWS CIDR via Tunnel1/Tunnel2

# From the AWS side:
ping -c4 <civo-vm-private-ip>
```

## Variables reference

### `Strongswan-script.sh`

| Variable | Where to get it |
|----------|----------------|
| `PUBLIC_IP` | Civo VM's public IP (must match the CGW in Terraform) |
| `LOCAL_SUBNET` | Your Civo network CIDR |
| `AWS_CIDR` | AWS VPC CIDR |
| `AWS_T1_PUBLIC` / `AWS_T2_PUBLIC` | `terraform output tunnel1_address` / `tunnel2_address` |
| `AWS_T1_PSK` / `AWS_T2_PSK` | `terraform output -json` (sensitive) |
| `T1_LOCAL_IP` / `T2_LOCAL_IP` | `terraform output tunnel1_cgw_inside_address` (add `/30`) |
| `T1_REMOTE_IP` / `T2_REMOTE_IP` | `terraform output tunnel1_vgw_inside_address` (add `/30`) |
| `LOCAL_GATEWAY_IP` | This VM's private IP — used for SNAT when forwarding to other subnet VMs |
| `SNAT_INTERFACE` | Interface name facing the local subnet (check with `ip route`) |

### `terraform-s2s/terraform.tfvars`

| Variable | Description |
|----------|-------------|
| `aws_region` | AWS region where your VPC lives |
| `aws_vpc_id` | Target AWS VPC |
| `aws_vpc_cidr` | AWS VPC CIDR |
| `aws_route_table_ids` | Route table(s) that need the Civo CIDR added |
| `aws_security_group_id` | SG of EC2 instances that need to receive ICMP from Civo |
| `civo_vm_public_ip` | Civo VM public IP — must match the Customer Gateway |
| `civo_subnet_cidr` | Civo subnet CIDR |
| `environment` | Label for resource tags (e.g. `dev`, `prod`) |

## Prerequisites

- **AWS**: IAM permissions for EC2 (VPN Gateway, Customer Gateway, VPN Connection, Route Tables, Security Groups)
- **Civo VM**: Ubuntu 22.04+, public IP, outbound UDP 500/4500 allowed
- **Civo firewall**: Allow inbound UDP 500, UDP 4500, and ICMP
- **Terraform**: `>= 1.3`, AWS provider `>= 5.42`


