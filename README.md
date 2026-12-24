# sms-mail

Forward received SMS messages to email from an OpenWrt device.

The mailer binds to the address of a configured interface, looks up that address's live PTR record, checks that the PTR name resolves back to the same IP, and uses the PTR hostname as SMTP HELO. Domain names, mailboxes, and IP ranges are not baked into the code; they come from `/etc/sms-mail.conf`.

## Requirements

- OpenWrt with LuCI
- `postfix`, `opendkim`, `flock`
- A public sending address with working forward-confirmed reverse DNS
- An SMS pool that writes messages under the configured `pool` directory

## Install

```sh
./install.sh root@192.168.1.1
```

Then edit `/etc/sms-mail.conf` on the device:

```
from=sms@example.com
to=user@example.net
bind_iface=wan
bind_cidr=
dkim_domain=example.com
```

`bind_iface` is the logical interface name. If the kernel device is not `l2tp-<iface>`, set `bind_dev` instead.

Create a DKIM key on the device and publish the matching DNS records. Do not commit private keys or the live config file.

## Behaviour

- Incoming SMS is queued, then sent as HTML mail with the message body, sender, recipient, Beijing receive time, and a short debug footer.
- A message is marked done only after the remote MX accepts it.
- HELO always follows the PTR currently published for the sending IP.
- If the sending IP has no matching PTR, delivery is deferred.

## LuCI

After install, open **Modem → SMS Mail**.

## License

This project is licensed under the MIT + NO CLAUDE License (MITNC-1.0). See [LICENSE](LICENSE).
