#!/bin/bash
set -euo pipefail

##############################################
# AWS VPN TUNNEL SETUP SCRIPT (Route-Based)
#
# Sets up a route-based IPsec VPN tunnel between
# a Civo VM and an AWS VPC using strongSwan.
#
# Usage:
#   sudo bash Strongswan-script.sh
#
# Safe to run multiple times (idempotent).
##############################################

##############################################
#  CHANGE ONLY THESE VALUES FOR A NEW VM
##############################################

PUBLIC_IP="<CIVO_VM_PUBLIC_IP>"          # Civo VM PUBLIC IP — must match the AWS Customer Gateway
LOCAL_SUBNET="192.168.1.0/24"           # Civo network CIDR  (leftsubnet)
AWS_CIDR="10.10.0.0/16"                 # AWS VPC CIDR       (rightsubnet)

# AWS VPN Tunnel Endpoints — from `terraform output`
AWS_T1_PUBLIC="<tunnel1_address from terraform output>"    # Tunnel 1 public IP
AWS_T2_PUBLIC="<tunnel2_address from terraform output>"    # Tunnel 2 public IP

# Pre-Shared Keys — from `terraform output`
AWS_T1_PSK="xxxxx"
AWS_T2_PSK="xxxxx"

# Tunnel inside IPs (169.254.x.x) — from `terraform output`
# LOCAL = CGW side (your Civo VM), REMOTE = VGW side (AWS)
T1_LOCAL_IP="<tunnel1_cgw_inside_address>/30"
T1_REMOTE_IP="<tunnel1_vgw_inside_address>/30"
T2_LOCAL_IP="<tunnel2_cgw_inside_address>/30"
T2_REMOTE_IP="<tunnel2_vgw_inside_address>/30"

# SNAT — only needed if other VMs in the subnet need to reach AWS through this VM
LOCAL_GATEWAY_IP="<THIS_VM_PRIVATE_IP>"   # This VM's private IP (SNAT source for forwarded traffic)
SNAT_INTERFACE="enp1s0"           # Interface facing the local subnet

# Auto-detect the default outbound interface (eth0, enp1s0, ens3, etc.)
PHYS_INTERFACE=$(ip route | grep default | awk '{print $5}' | head -1)
PHYS_INTERFACE="${PHYS_INTERFACE:-eth0}"

##############################################
# INSTALL STRONGSWAN
# DEBIAN_FRONTEND=noninteractive prevents
# iptables-persistent from blocking on a
# "Save current rules? [yes/no]" prompt when
# the script is run over SSH.
##############################################
echo "=== Installing strongSwan ==="
DEBIAN_FRONTEND=noninteractive apt-get update -q
DEBIAN_FRONTEND=noninteractive apt-get install -y strongswan netfilter-persistent iptables-persistent

##############################################
# ENABLE IP FORWARDING
##############################################
echo "=== Enabling IP forwarding ==="
cat > /etc/sysctl.d/99-ipforward.conf <<EOF
net.ipv4.ip_forward=1
net.ipv4.conf.all.accept_redirects=0
net.ipv4.conf.all.send_redirects=0
EOF
sysctl -p /etc/sysctl.d/99-ipforward.conf

##############################################
# CREATE /etc/ipsec.conf  (ROUTE-BASED)
##############################################
echo "=== Writing /etc/ipsec.conf ==="
cat > /etc/ipsec.conf <<EOF
config setup
    charondebug="all"
    uniqueids=yes
    strictcrlpolicy=no

conn Tunnel1
    type=tunnel
    auto=add
    keyexchange=ikev2
    authby=psk

    left=%any
    leftid=$PUBLIC_IP
    leftsubnet=$LOCAL_SUBNET

    right=$AWS_T1_PUBLIC
    rightsubnet=$AWS_CIDR

    aggressive=no
    ikelifetime=28800s
    lifetime=3600s
    margintime=270s
    rekey=yes
    rekeyfuzz=100%
    fragmentation=yes
    replay_window=1024
    dpddelay=30s
    dpdtimeout=120s
    dpdaction=restart
    ike=aes128-sha1-modp1024
    esp=aes128-sha1-modp1024
    keyingtries=%forever
    mark=100
    leftupdown="/etc/ipsec.d/aws-updown.sh -ln Tunnel1 -ll $T1_LOCAL_IP -lr ${T1_REMOTE_IP%/*}/30 -m 100 -r $AWS_CIDR"

conn Tunnel2
    type=tunnel
    auto=add
    keyexchange=ikev2
    authby=psk

    left=%any
    leftid=$PUBLIC_IP
    leftsubnet=$LOCAL_SUBNET

    right=$AWS_T2_PUBLIC
    rightsubnet=$AWS_CIDR

    aggressive=no
    ikelifetime=28800s
    lifetime=3600s
    margintime=270s
    rekey=yes
    rekeyfuzz=100%
    fragmentation=yes
    replay_window=1024
    dpddelay=30s
    dpdtimeout=120s
    dpdaction=restart
    ike=aes128-sha1-modp1024
    esp=aes128-sha1-modp1024
    keyingtries=%forever
    mark=200
    leftupdown="/etc/ipsec.d/aws-updown.sh -ln Tunnel2 -ll $T2_LOCAL_IP -lr ${T2_REMOTE_IP%/*}/30 -m 200 -r $AWS_CIDR"
EOF

##############################################
# CREATE PSK FILE
##############################################
echo "=== Writing /etc/ipsec.secrets ==="
cat > /etc/ipsec.secrets <<EOF
$PUBLIC_IP $AWS_T1_PUBLIC : PSK "$AWS_T1_PSK"
$PUBLIC_IP $AWS_T2_PUBLIC : PSK "$AWS_T2_PSK"
EOF
chmod 600 /etc/ipsec.secrets

##############################################
# CREATE AWS UPDOWN SCRIPT
# Runs on tunnel up/down to manage VTI
# interfaces, sysctl tweaks, routes, and
# iptables marks for correct ESP routing.
##############################################
echo "=== Creating /etc/ipsec.d/aws-updown.sh ==="
mkdir -p /etc/ipsec.d
cat > /etc/ipsec.d/aws-updown.sh <<'UPSCRIPT'
#!/bin/bash

while [[ $# > 1 ]]; do
    case ${1} in
        -ln|--link-name)
            TUNNEL_NAME="${2}"
            TUNNEL_PHY_INTERFACE="${PLUTO_INTERFACE}"
            shift
            ;;
        -ll|--link-local)
            TUNNEL_LOCAL_ADDRESS="${2}"
            TUNNEL_LOCAL_ENDPOINT="${PLUTO_ME}"
            shift
            ;;
        -lr|--link-remote)
            TUNNEL_REMOTE_ADDRESS="${2}"
            TUNNEL_REMOTE_ENDPOINT="${PLUTO_PEER}"
            shift
            ;;
        -m|--mark)
            TUNNEL_MARK="${2}"
            shift
            ;;
        -r|--static-route)
            TUNNEL_STATIC_ROUTE="${2}"
            shift
            ;;
        *)
            echo "${0}: Unknown argument \"${1}\"" >&2
            ;;
    esac
    shift
done

create_interface() {
    ip link add ${TUNNEL_NAME} type vti local ${TUNNEL_LOCAL_ENDPOINT} remote ${TUNNEL_REMOTE_ENDPOINT} key ${TUNNEL_MARK} 2>/dev/null || true
    ip addr add ${TUNNEL_LOCAL_ADDRESS} dev ${TUNNEL_NAME} 2>/dev/null || true
    ip link set ${TUNNEL_NAME} up mtu 1419
}

configure_sysctl() {
    sysctl -w net.ipv4.ip_forward=1
    sysctl -w net.ipv4.conf.${TUNNEL_NAME}.rp_filter=2
    sysctl -w net.ipv4.conf.${TUNNEL_NAME}.disable_policy=1
    sysctl -w net.ipv4.conf.${TUNNEL_PHY_INTERFACE}.disable_xfrm=1
    sysctl -w net.ipv4.conf.${TUNNEL_PHY_INTERFACE}.disable_policy=1
}

add_route() {
    # Use the VM's own private IP as the route source so reply traffic
    # goes back through the same tunnel (not the default gateway).
    PHYS_IF=$(ip route | grep default | awk '{print $5}' | head -1)
    LOCAL_IP=$(ip addr show ${PHYS_IF} 2>/dev/null | grep "inet " | awk '{print $2}' | cut -d/ -f1)
    LOCAL_IP="${LOCAL_IP:-${TUNNEL_LOCAL_ENDPOINT}}"

    IFS=',' read -ra route <<< "${TUNNEL_STATIC_ROUTE}"
    for i in "${route[@]}"; do
        ip route del ${i} dev ${TUNNEL_NAME} 2>/dev/null || true
        ip route add ${i} dev ${TUNNEL_NAME} src ${LOCAL_IP} metric ${TUNNEL_MARK} 2>/dev/null || true
    done

    iptables -t mangle -C FORWARD -o ${TUNNEL_NAME} -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || \
        iptables -t mangle -A FORWARD -o ${TUNNEL_NAME} -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
    iptables -t mangle -C INPUT -p esp -s ${TUNNEL_REMOTE_ENDPOINT} -d ${TUNNEL_LOCAL_ENDPOINT} -j MARK --set-xmark ${TUNNEL_MARK} 2>/dev/null || \
        iptables -t mangle -A INPUT -p esp -s ${TUNNEL_REMOTE_ENDPOINT} -d ${TUNNEL_LOCAL_ENDPOINT} -j MARK --set-xmark ${TUNNEL_MARK}
    iptables -t mangle -C OUTPUT -o ${TUNNEL_NAME} -j MARK --set-xmark ${TUNNEL_MARK} 2>/dev/null || \
        iptables -t mangle -A OUTPUT -o ${TUNNEL_NAME} -j MARK --set-xmark ${TUNNEL_MARK}
    ip route flush table 220 2>/dev/null || true
}

cleanup() {
    IFS=',' read -ra route <<< "${TUNNEL_STATIC_ROUTE}"
    for i in "${route[@]}"; do
        ip route del ${i} dev ${TUNNEL_NAME} metric ${TUNNEL_MARK} 2>/dev/null || true
    done
    iptables -t mangle -D FORWARD -o ${TUNNEL_NAME} -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || true
    iptables -t mangle -D INPUT -p esp -s ${TUNNEL_REMOTE_ENDPOINT} -d ${TUNNEL_LOCAL_ENDPOINT} -j MARK --set-xmark ${TUNNEL_MARK} 2>/dev/null || true
    iptables -t mangle -D OUTPUT -o ${TUNNEL_NAME} -j MARK --set-xmark ${TUNNEL_MARK} 2>/dev/null || true
    ip route flush cache 2>/dev/null || true
}

delete_interface() {
    ip link set ${TUNNEL_NAME} down 2>/dev/null || true
    ip link del ${TUNNEL_NAME} 2>/dev/null || true
}

case "${PLUTO_VERB}" in
    up-client)
        create_interface
        configure_sysctl
        add_route
        ;;
    down-client)
        cleanup
        delete_interface
        ;;
esac
UPSCRIPT
chmod 744 /etc/ipsec.d/aws-updown.sh

##############################################
# CONFIGURE CHARON (DISABLE AUTO ROUTES)
# charon's built-in route installer conflicts
# with the VTI-based routing done by the
# updown script — disable it.
##############################################
echo "=== Configuring charon ==="
if [ -f /etc/strongswan.d/charon.conf ]; then
    sed -i 's/# install_routes = yes/install_routes = no/' /etc/strongswan.d/charon.conf
    grep -q "install_routes = no" /etc/strongswan.d/charon.conf || \
        echo "install_routes = no" >> /etc/strongswan.d/charon.conf
fi

##############################################
# FLUSH OLD STATE & RESTART
##############################################
echo "=== Restarting IPsec ==="
ip route del "$AWS_CIDR" dev Tunnel1 2>/dev/null || true
ip route del "$AWS_CIDR" dev Tunnel2 2>/dev/null || true
ip route del "$AWS_CIDR" dev "$PHYS_INTERFACE" 2>/dev/null || true
ip xfrm state flush
ip xfrm policy flush
ipsec restart
sleep 5

##############################################
# BRING UP TUNNELS
##############################################
echo "=== Starting tunnels ==="
ipsec up Tunnel1 || true
ipsec up Tunnel2 || true
sleep 3

# The updown script sets routes with the correct src IP, but re-apply
# here as a safety net in case the updown script ran before the VTI
# interface had a proper local address.
echo "=== Verifying routes ==="
LOCAL_IP=$(ip addr show "$PHYS_INTERFACE" | grep "inet " | awk '{print $2}' | cut -d/ -f1)
if [ -n "$LOCAL_IP" ]; then
    ip route del "$AWS_CIDR" dev Tunnel1 2>/dev/null || true
    ip route del "$AWS_CIDR" dev Tunnel2 2>/dev/null || true
    ip route add "$AWS_CIDR" dev Tunnel1 src "$LOCAL_IP" metric 100 2>/dev/null || true
    ip route add "$AWS_CIDR" dev Tunnel2 src "$LOCAL_IP" metric 200 2>/dev/null || true
fi

##############################################
# FORWARD TRAFFIC
# Only needed if other VMs in LOCAL_SUBNET
# should reach AWS through this VM.
##############################################
echo "=== Configuring forwarding/SNAT ==="
iptables -C FORWARD -s "$LOCAL_SUBNET" -d "$AWS_CIDR" -j ACCEPT 2>/dev/null || \
    iptables -A FORWARD -s "$LOCAL_SUBNET" -d "$AWS_CIDR" -j ACCEPT
iptables -C FORWARD -s "$AWS_CIDR" -d "$LOCAL_SUBNET" -j ACCEPT 2>/dev/null || \
    iptables -A FORWARD -s "$AWS_CIDR" -d "$LOCAL_SUBNET" -j ACCEPT
iptables -t nat -C POSTROUTING -s "$AWS_CIDR" -d "$LOCAL_SUBNET" -o "$SNAT_INTERFACE" -j SNAT --to-source "$LOCAL_GATEWAY_IP" 2>/dev/null || \
    iptables -t nat -A POSTROUTING -s "$AWS_CIDR" -d "$LOCAL_SUBNET" -o "$SNAT_INTERFACE" -j SNAT --to-source "$LOCAL_GATEWAY_IP"
netfilter-persistent save

##############################################
# STATUS
##############################################
echo ""
ipsec statusall

echo ""
echo "=== DONE ==="
echo ""
echo "Verify:"
echo "  sudo ipsec statusall"
echo "  ip route show"
echo "  ping -c4 <aws-private-ip>"
echo ""
echo "Debug:"
echo "  sudo tcpdump -n -i any proto esp        # should see ESP packets"
echo "  sudo tcpdump -n -i Tunnel1 icmp         # should see ICMP inside tunnel"
