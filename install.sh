#!/bin/sh
# Install sms-mail onto an OpenWrt device over SSH.
# Usage: ./install.sh root@192.168.1.1

set -eu
TARGET=${1:-}
[ -n "$TARGET" ] || { echo "usage: $0 user@host" >&2; exit 1; }

ROOT=$(CDPATH= cd -- "$(dirname "$0")" && pwd)

scp -O \
	"$ROOT/usr/share/sms-mail/sms-mail-common.sh" \
	"$ROOT/usr/share/sms-mail/l2tp-bind.sh" \
	"$ROOT/usr/share/sms-mail/sms-forward.sh" \
	"$ROOT/usr/share/sms-mail/sms-mail-ctl.sh" \
	"$ROOT/usr/share/sms-mail/apply-opendkim.sh" \
	"$TARGET:/tmp/"

scp -O "$ROOT/etc/init.d/sms-mail" "$TARGET:/tmp/sms-mail.init"
scp -O "$ROOT/etc/mu300/sms-hook" "$TARGET:/tmp/sms-hook"
scp -O "$ROOT/etc/hotplug.d/iface/30-sms-mail-l2tp" "$TARGET:/tmp/30-sms-mail-l2tp"
scp -O "$ROOT/etc/sms-mail.conf.example" "$TARGET:/tmp/sms-mail.conf.example"
scp -O "$ROOT/usr/share/luci/menu.d/luci-app-sms-mail.json" "$TARGET:/tmp/luci-app-sms-mail.menu.json"
scp -O "$ROOT/usr/share/rpcd/acl.d/luci-app-sms-mail.json" "$TARGET:/tmp/luci-app-sms-mail.acl.json"
scp -O "$ROOT/www/luci-static/resources/view/sms-mail/status.js" "$TARGET:/tmp/sms-mail-status.js"

ssh "$TARGET" 'sh -s' <<'EOF'
set -eu
mkdir -p /usr/share/sms-mail /etc/sms-mail/jobs /etc/mu300 /etc/hotplug.d/iface \
	/usr/share/luci/menu.d /usr/share/rpcd/acl.d \
	/www/luci-static/resources/view/sms-mail
mv /tmp/sms-mail-common.sh /tmp/l2tp-bind.sh /tmp/sms-forward.sh \
	/tmp/sms-mail-ctl.sh /tmp/apply-opendkim.sh /usr/share/sms-mail/
chmod 755 /usr/share/sms-mail/*.sh
mv /tmp/sms-mail.init /etc/init.d/sms-mail
chmod 755 /etc/init.d/sms-mail
mv /tmp/sms-hook /etc/mu300/sms-hook
chmod 755 /etc/mu300/sms-hook
mv /tmp/30-sms-mail-l2tp /etc/hotplug.d/iface/30-sms-mail-l2tp
chmod 755 /etc/hotplug.d/iface/30-sms-mail-l2tp
mv /tmp/luci-app-sms-mail.menu.json /usr/share/luci/menu.d/luci-app-sms-mail.json
mv /tmp/luci-app-sms-mail.acl.json /usr/share/rpcd/acl.d/luci-app-sms-mail.json
mv /tmp/sms-mail-status.js /www/luci-static/resources/view/sms-mail/status.js
if [ ! -f /etc/sms-mail.conf ]; then
	mv /tmp/sms-mail.conf.example /etc/sms-mail.conf
	chmod 600 /etc/sms-mail.conf
else
	rm -f /tmp/sms-mail.conf.example
fi
/usr/share/sms-mail/apply-opendkim.sh || true
/etc/init.d/sms-mail enable
/etc/init.d/sms-mail restart
echo "sms-mail installed"
EOF
