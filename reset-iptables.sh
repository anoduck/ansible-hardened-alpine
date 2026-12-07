#!/usr/bin/env sh

# Ansible continues to trip over its own feet, causing iptable rules to get
# loaded.

for t in iptables ip6tables; do
  $t -P INPUT ACCEPT; $t -P OUTPUT ACCEPT; $t -P FORWARD ACCEPT
  $t -F; $t -X
done
echo "Done!"
