#!/bin/sh
set -eu

# Restrict gateway traffic with firewall rules. Forwarding is dropped by policy.
# IP forwarding is also set to 0 via compose sysctls.
iptables -F
iptables -X
iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT DROP
iptables -A INPUT -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT
iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# Business subnet may only reach the local proxy listener.
iptables -A INPUT -s 172.31.240.0/24 -p tcp --dport 18080 -j ACCEPT

# Outbound non-loopback traffic is allowed ONLY to the configured upstream proxy IP and port.
iptables -A OUTPUT -p tcp -d "$UPSTREAM_PROXY_IP" --dport "${UPSTREAM_PROXY_PORT:-48112}" -j ACCEPT

ip6tables -F || true
ip6tables -P INPUT DROP || true
ip6tables -P FORWARD DROP || true
ip6tables -P OUTPUT DROP || true

exec python3 /usr/local/sbin/gateway_proxy.py
