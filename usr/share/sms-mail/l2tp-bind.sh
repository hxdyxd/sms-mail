#!/bin/sh
# Bind outbound SMTP to the configured interface address.
# HELO is taken from the live PTR of that address, then confirmed by forward DNS.

set -u
export PATH="/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

. /usr/share/sms-mail/sms-mail-common.sh

IP=$(bind_ip)
if [ -z "$IP" ] || ! is_ipv4 "$IP"; then
	logger -t sms-mail "outbound bind IP unavailable, mail deferred"
	exit 1
fi

CIDR=$(conf_get bind_cidr "$(conf_get l2tp_cidr)")
if [ -n "$CIDR" ] && ! in_cidr "$IP" "$CIDR"; then
	logger -t sms-mail "outbound IP $IP is outside configured CIDR"
	exit 1
fi

HELO=$(fcrdns_name "$IP")
if [ -z "$HELO" ]; then
	logger -t sms-mail "no matching PTR for $IP, mail deferred"
	exit 1
fi

CUR=$(postconf -h smtp_bind_address 2>/dev/null || true)
CUR_HELO=$(postconf -h smtp_helo_name 2>/dev/null || true)
postconf -e "smtp_bind_address = $IP"
postconf -e "smtp_helo_name = $HELO"
postconf -e "smtp_tls_security_level = may"
if [ "$CUR" != "$IP" ] || [ "$CUR_HELO" != "$HELO" ]; then
	postfix reload >/dev/null 2>&1 || true
	logger -t sms-mail "smtp bind $IP helo $HELO"
fi
echo "$IP"
exit 0
