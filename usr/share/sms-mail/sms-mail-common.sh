#!/bin/sh
# Shared helpers for sms-mail. Site-specific values come from the config file.

CONF=${SMS_MAIL_CONF:-/etc/sms-mail.conf}

conf_get() {
	key=$1
	def=${2:-}
	[ -r "$CONF" ] || { echo "$def"; return; }
	val=$(awk -F= -v k="$key" '$1==k { print substr($0, length(k)+2); exit }' "$CONF")
	[ -n "$val" ] && echo "$val" || echo "$def"
}

is_ipv4() {
	echo "$1" | awk -F. '
		NF==4 && $1~/^[0-9]+$/ && $2~/^[0-9]+$/ && $3~/^[0-9]+$/ && $4~/^[0-9]+$/ &&
		$1<=255 && $2<=255 && $3<=255 && $4<=255 { exit 0 }
		{ exit 1 }
	'
}

ip_to_int() {
	echo "$1" | awk -F. '{ print ($1*16777216)+($2*65536)+($3*256)+$4 }'
}

in_cidr() {
	ip=$1
	cidr=$2
	[ -n "$cidr" ] || return 0
	echo "$cidr" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$' || return 1
	net=${cidr%/*}
	bits=${cidr#*/}
	[ "$bits" -ge 0 ] && [ "$bits" -le 32 ] || return 1
	is_ipv4 "$ip" && is_ipv4 "$net" || return 1
	ipn=$(ip_to_int "$ip")
	netn=$(ip_to_int "$net")
	mask=0
	[ "$bits" -eq 0 ] || mask=$(( (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF ))
	[ $(( ipn & mask )) -eq $(( netn & mask )) ]
}

bind_iface_name() {
	conf_get bind_iface "$(conf_get l2tp_iface)"
}

bind_dev_name() {
	dev=$(conf_get bind_dev)
	if [ -n "$dev" ]; then
		echo "$dev"
		return
	fi
	iface=$(bind_iface_name)
	[ -n "$iface" ] || return 1
	case $iface in
		l2tp-*) echo "$iface" ;;
		*) echo "l2tp-$iface" ;;
	esac
}

bind_ip() {
	dev=$(bind_dev_name) || return 1
	ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{ print $4 }' | cut -d/ -f1 | head -n1
}

lookup_ptr() {
	ip=$1
	is_ipv4 "$ip" || return 1
	nslookup "$ip" 2>/dev/null | awk '
		$0 ~ /name =/ {
			name=$NF
			sub(/\.$/, "", name)
			print name
			exit
		}
	'
}

lookup_a() {
	name=$1
	[ -n "$name" ] || return 1
	if command -v resolveip >/dev/null 2>&1; then
		resolveip -4 "$name" 2>/dev/null | head -n1
		return
	fi
	nslookup "$name" 2>/dev/null | awk '
		/^Name:/ { seen=1; next }
		seen && /^Address: / { print $2; exit }
		seen && /^Address[[:space:]]/ { print $2; exit }
	'
}

# Return the live PTR hostname only when forward DNS confirms the same IP.
fcrdns_name() {
	ip=$1
	ptr=$(lookup_ptr "$ip")
	[ -n "$ptr" ] || return 1
	fwd=$(lookup_a "$ptr")
	[ "$fwd" = "$ip" ] || return 1
	echo "$ptr"
}

mail_domain() {
	from=$(conf_get from)
	dkim=$(conf_get dkim_domain)
	if [ -n "$dkim" ]; then
		echo "$dkim"
		return
	fi
	echo "${from#*@}"
}
