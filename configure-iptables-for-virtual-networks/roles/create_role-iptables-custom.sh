#!/bin/bash

set -e

ROLE_NAME="iptables-custom"
AUTHOR="Unknown"
DESCRIPTION="Rola realizująca Base Hardening + Virtual Networks (z bezpiecznym mechanizmem flush)."

usage() {
    echo "Użycie: $0 -n <nazwa_roli> [-a <autor>]"
    exit 1
}

while getopts ":n:a:d:" opt; do
  case $opt in
    n) ROLE_NAME="$OPTARG" ;;
    a) AUTHOR="$OPTARG" ;;
    d) DESCRIPTION="$OPTARG" ;;
    \?) usage ;;
  esac
done

if [ -d "$ROLE_NAME" ]; then
    echo "Błąd: Katalog '$ROLE_NAME' już istnieje!"
    exit 1
fi

echo "Tworzenie bezpiecznej roli '$ROLE_NAME'..."

mkdir -p "$ROLE_NAME"/{defaults,files,handlers,meta,tasks,templates,tests,vars}

# 1. defaults/main.yml
cat <<EOF > "$ROLE_NAME/defaults/main.yml"
---
# --- BASE CONFIGURATION ---
iptables_open_tcp_ports: [22]
# Docelowa polityka (ustawiana na samym końcu)
iptables_final_input_policy: DROP
iptables_final_forward_policy: DROP

# --- VIRTUAL NETWORKS CONFIGURATION ---
iptables_virtual_networks: []
  # - name: "docker_bridge"
  #   interface: "docker0"
  #   cidr: "172.17.0.0/16"
  #   nat: true
EOF

# 2. tasks/main.yml - Z POPRAWKĄ BEZPIECZEŃSTWA
cat <<EOF > "$ROLE_NAME/tasks/main.yml"
---
# ==============================================================================
# ETAP 0: SAFETY FIRST (Zapobieganie odcięciu przy Flush)
# ==============================================================================

- name: (Safety) Ustawienie domyślnych polityk na ACCEPT przed czyszczeniem
  # To zapobiega rozłączeniu SSH w momencie wykonania flush,
  # jeśli poprzednia polityka była ustawiona na DROP.
  ansible.builtin.iptables:
    chain: "{{ item }}"
    policy: ACCEPT
  loop:
    - INPUT
    - FORWARD
    - OUTPUT

- name: Flush existing rules (Start from zero)
  ansible.builtin.iptables:
    flush: yes

- name: Flush existing NAT rules
  ansible.builtin.iptables:
    table: nat
    flush: yes

# ==============================================================================
# ETAP 1: BASE CONFIGURATION
# ==============================================================================

- name: Włączenie IP Forwarding
  ansible.posix.sysctl:
    name: net.ipv4.ip_forward
    value: '1'
    sysctl_set: yes
    state: present
    reload: yes

- name: Base - Allow Loopback
  ansible.builtin.iptables:
    chain: INPUT
    in_interface: lo
    jump: ACCEPT

- name: Base - Allow Established/Related (INPUT)
  ansible.builtin.iptables:
    chain: INPUT
    ctstate: ESTABLISHED,RELATED
    jump: ACCEPT

- name: Base - Allow Established/Related (FORWARD)
  ansible.builtin.iptables:
    chain: FORWARD
    ctstate: ESTABLISHED,RELATED
    jump: ACCEPT

- name: Base - Allow SSH (and other admin ports)
  ansible.builtin.iptables:
    chain: INPUT
    protocol: tcp
    destination_port: "{{ item }}"
    jump: ACCEPT
  loop: "{{ iptables_open_tcp_ports }}"

# ==============================================================================
# ETAP 2: VIRTUAL NETWORKS (Pętla)
# ==============================================================================

- name: VNET - Allow INPUT from virtual nets
  ansible.builtin.iptables:
    chain: INPUT
    in_interface: "{{ item.interface }}"
    source: "{{ item.cidr }}"
    jump: ACCEPT
    comment: "Allow input from {{ item.name }}"
  loop: "{{ iptables_virtual_networks }}"
  when: iptables_virtual_networks is defined

- name: VNET - Allow FORWARD from virtual nets
  ansible.builtin.iptables:
    chain: FORWARD
    in_interface: "{{ item.interface }}"
    source: "{{ item.cidr }}"
    jump: ACCEPT
    comment: "Allow forwarding from {{ item.name }}"
  loop: "{{ iptables_virtual_networks }}"
  when: iptables_virtual_networks is defined

- name: VNET - Enable NAT (Masquerade)
  ansible.builtin.iptables:
    table: nat
    chain: POSTROUTING
    source: "{{ item.cidr }}"
    out_interface: "!{{ item.interface }}"
    jump: MASQUERADE
    comment: "NAT for {{ item.name }}"
  loop: "{{ iptables_virtual_networks }}"
  when: 
    - iptables_virtual_networks is defined
    - item.nat | default(false) | bool

# ==============================================================================
# ETAP 3: LOCKDOWN & SAVE (Zamykamy drzwi)
# ==============================================================================

- name: Set final INPUT policy to DROP
  ansible.builtin.iptables:
    chain: INPUT
    policy: "{{ iptables_final_input_policy }}"

- name: Set final FORWARD policy to DROP
  ansible.builtin.iptables:
    chain: FORWARD
    policy: "{{ iptables_final_forward_policy }}"

- name: Trigger save rules handler
  ansible.builtin.command: /bin/true
  notify: Save iptables rules
EOF

# 3. handlers/main.yml
cat <<EOF > "$ROLE_NAME/handlers/main.yml"
---
- name: Save iptables rules
  listen: "Save iptables rules"
  block:
    - name: Save rules (Debian/Ubuntu)
      ansible.builtin.shell: netfilter-persistent save
      when: ansible_os_family == "Debian"

    - name: Save rules (RHEL/CentOS)
      ansible.builtin.shell: service iptables save
      when: ansible_os_family == "RedHat"
EOF

# 4. meta/main.yml
cat <<EOF > "$ROLE_NAME/meta/main.yml"
---
galaxy_info:
  author: $AUTHOR
  description: $DESCRIPTION
  company: internal
  license: MIT
  min_ansible_version: 2.9
  platforms:
    - name: Ubuntu
      versions: [all]
    - name: EL
      versions: [8, 9]
dependencies: []
collections:
  - name: ansible.posix
EOF

# 5. README.md
cat <<EOF > "$ROLE_NAME/README.md"
# Ansible Role: $ROLE_NAME

## Bezpieczeństwo
Rola realizuje mechanizm **SAFE FLUSH**:
1. Ustawia polityki INPUT/FORWARD/OUTPUT na \`ACCEPT\`.
2. Czyści wszystkie reguły (Flush).
3. Aplikuje nowe reguły (Base + Virtual Networks).
4. Na samym końcu zmienia polityki na \`DROP\`.

To zapobiega utracie połączenia SSH w trakcie rekonfiguracji.
EOF

# 6. requirements.yml
cat <<EOF > "$ROLE_NAME/requirements.yml"
---
collections:
  - name: ansible.posix
EOF

# 7. Reszta
echo "---" > "$ROLE_NAME/vars/main.yml"
cat <<EOF > "$ROLE_NAME/tests/test.yml"
---
- hosts: localhost
  remote_user: root
  roles:
    - $ROLE_NAME
EOF
echo "localhost" > "$ROLE_NAME/tests/inventory"

echo "Sukces! Rola '$ROLE_NAME' (z bezpiecznym resetem reguł) została utworzona."

