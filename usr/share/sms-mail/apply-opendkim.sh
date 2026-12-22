#!/bin/sh
# Write OpenDKIM runtime config from /etc/sms-mail.conf.

set -u
export PATH="/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

. /usr/share/sms-mail/sms-mail-common.sh

DOMAIN=$(mail_domain)
SELECTOR=$(conf_get dkim_selector sms)
KEYFILE=$(conf_get dkim_key /etc/opendkim/sms.private)
SOCKET=$(conf_get dkim_socket inet:8891@127.0.0.1)
CONF_OUT=${OPENDKIM_CONF:-/etc/opendkim.conf}

[ -n "$DOMAIN" ] || exit 1
[ -r "$KEYFILE" ] || exit 1

tmp=$CONF_OUT.tmp.$$
cat > "$tmp" <<EOF
Syslog			yes
UMask			007
Mode			s
Canonicalization	relaxed/simple
Domain			$DOMAIN
Selector		$SELECTOR
KeyFile			$KEYFILE
Socket			$SOCKET
UserID			opendkim:opendkim
PidFile			/var/run/opendkim/opendkim.pid
OversignHeaders		From
RequireSafeKeys		no
EOF
mv "$tmp" "$CONF_OUT"
chmod 600 "$CONF_OUT"
exit 0
