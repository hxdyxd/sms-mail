#!/bin/sh
# JSON control interface for the SMS mail LuCI page.

set -u
export PATH="/opt/mu300/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
export LC_ALL=C

. /usr/share/sms-mail/sms-mail-common.sh
STATE=${SMS_MAIL_STATE:-/etc/sms-mail}
JOBS=$STATE/jobs
SEEN=$STATE/seen
QUEUE=$STATE/queue
LOG=$STATE/log

mkdir -p "$STATE" "$JOBS"
touch "$SEEN" "$QUEUE" "$LOG"

json_str() {
	printf '%s' "$1" | awk '
		BEGIN { printf "\"" }
		{
			gsub(/\\/, "\\\\")
			gsub(/"/, "\\\"")
			gsub(/\r/, "\\r")
			gsub(/\t/, "\\t")
			if (NR > 1) printf "\\n"
			printf "%s", $0
		}
		END { printf "\"" }
	'
}

json_bool() {
	[ "$1" = 1 ] || [ "$1" = true ] && echo true || echo false
}

msg_field() {
	file=$1
	key=$2
	awk -v k="$key" '
		$0=="" { exit }
		index($0, k ": ")==1 { print substr($0, length(k)+3); exit }
	' "$file"
}

msg_body() {
	awk 'BEGIN{p=0} p{print} $0==""{p=1}' "$1"
}

sms_title() {
	text=$1
	title=$(printf '%s\n' "$text" | sed -n 's/.*【\([^】]*\)】.*/\1/p' | head -n1)
	if [ -n "$title" ]; then
		echo "$title"
		return
	fi
	printf '%s\n' "$text" | awk 'NF{ print; exit }'
}

job_get() {
	id=$1
	key=$2
	def=${3:-}
	f=$JOBS/$id
	[ -r "$f" ] || { echo "$def"; return; }
	val=$(awk -F= -v k="$key" '$1==k { print substr($0, length(k)+2); exit }' "$f")
	[ -n "$val" ] && echo "$val" || echo "$def"
}

valid_email() {
	echo "$1" | grep -Eq '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
}

proc_running() {
	ps | grep -v grep | grep -q "$1"
}

cmd_status() {
	enabled=$(conf_get enabled 1)
	from=$(conf_get from)
	to=$(conf_get to)
	retry_interval=$(conf_get retry_interval 60)
	retry_max=$(conf_get retry_max 8)
	pool=$(conf_get pool /etc/mu300/sms-pool)
	msisdn=$(ubus call mu300dash status 2>/dev/null | jsonfilter -e '@.msisdn' 2>/dev/null)
	[ -n "$msisdn" ] || msisdn=$(ubus call mu300dash status 2>/dev/null | jsonfilter -e '@.cell.msisdn' 2>/dev/null)
	l2tp_ip=$(/usr/share/sms-mail/l2tp-bind.sh 2>/dev/null || true)
	bind_ip=$(postconf -h smtp_bind_address 2>/dev/null || true)
	helo=$(postconf -h smtp_helo_name 2>/dev/null || true)
	running=0
	proc_running '/usr/share/sms-mail/sms-forward.sh run' && running=1
	postfix=0
	postfix status >/dev/null 2>&1 && postfix=1
	opendkim=0
	proc_running '/usr/sbin/opendkim' && opendkim=1
	queued=$(grep -c . "$QUEUE" 2>/dev/null || true)
	seen=$(grep -c . "$SEEN" 2>/dev/null || true)
	[ -n "$queued" ] || queued=0
	[ -n "$seen" ] || seen=0

	printf '{'
	printf '"ok":true,'
	printf '"enabled":%s,' "$(json_bool "$enabled")"
	printf '"running":%s,' "$(json_bool "$running")"
	printf '"postfix":%s,' "$(json_bool "$postfix")"
	printf '"opendkim":%s,' "$(json_bool "$opendkim")"
	printf '"from":%s,' "$(json_str "$from")"
	printf '"to":%s,' "$(json_str "$to")"
	printf '"helo":%s,' "$(json_str "$helo")"
	printf '"retry_interval":%s,' "$retry_interval"
	printf '"retry_max":%s,' "$retry_max"
	printf '"msisdn":%s,' "$(json_str "${msisdn:-}")"
	printf '"l2tp_ip":%s,' "$(json_str "${l2tp_ip:-}")"
	printf '"bind_ip":%s,' "$(json_str "${bind_ip:-}")"
	printf '"queued":%s,' "$queued"
	printf '"seen":%s,' "$seen"
	printf '"time":%s,' "$(json_str "$(date '+%Y-%m-%d %H:%M:%S')")"

	printf '"messages":['
	first=1
	msgdir=$pool/msg
	if [ -d "$msgdir" ]; then
		for f in "$msgdir"/*; do
			[ -f "$f" ] || continue
			id=$(basename "$f")
			dir=$(msg_field "$f" dir)
			[ "$dir" = mt ] || continue
			from_num=$(msg_field "$f" from)
			scts=$(msg_field "$f" scts)
			text=$(msg_body "$f")
			title=$(sms_title "$text")
			preview=$(printf '%s' "$text" | tr '\n' ' ' | awk '{ print substr($0, 1, 60) }')
			state=$(job_get "$id" state)
			if [ -z "$state" ]; then
				if grep -qx "$id" "$SEEN" 2>/dev/null; then
					state=legacy
				elif grep -qx "$id" "$QUEUE" 2>/dev/null; then
					state=pending
				else
					state=new
				fi
			fi
			[ $first -eq 1 ] || printf ','
			first=0
			printf '{'
			printf '"id":%s,' "$(json_str "$id")"
			printf '"from":%s,' "$(json_str "$from_num")"
			printf '"time":%s,' "$(json_str "$scts")"
			printf '"title":%s,' "$(json_str "$title")"
			printf '"preview":%s,' "$(json_str "$preview")"
			printf '"state":%s,' "$(json_str "$state")"
			printf '"attempts":%s,' "$(job_get "$id" attempts 0)"
			printf '"qid":%s,' "$(json_str "$(job_get "$id" qid)")"
			printf '"error":%s' "$(json_str "$(job_get "$id" last_error)")"
			printf '}'
		done
	fi
	printf '],'

	printf '"events":['
	first=1
	if [ -s "$LOG" ]; then
		tail -n 40 "$LOG" | while IFS="$(printf '\t')" read -r ts id kind result detail; do
			[ -n "$ts" ] || continue
			[ $first -eq 1 ] || printf ','
			first=0
			human=$(date -d "@$ts" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -D %s -d "$ts" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$ts")
			printf '{'
			printf '"time":%s,' "$(json_str "$human")"
			printf '"id":%s,' "$(json_str "$id")"
			printf '"result":%s,' "$(json_str "$result")"
			printf '"detail":%s' "$(json_str "$detail")"
			printf '}'
		done
	fi
	printf ']'
	printf '}\n'
}

write_conf() {
	enabled=$1
	from=$2
	to=$3
	retry_interval=$4
	retry_max=$5
	tmp=$CONF.tmp.$$
	cat > "$tmp" <<EOF
# Local SMTP + SMS email forwarding. Root-only.
enabled=$enabled
from=$from
to=$to
bind_iface=$(conf_get bind_iface "$(conf_get l2tp_iface)")
bind_dev=$(conf_get bind_dev)
bind_cidr=$(conf_get bind_cidr "$(conf_get l2tp_cidr)")
dkim_domain=$(conf_get dkim_domain)
dkim_selector=$(conf_get dkim_selector sms)
dkim_key=$(conf_get dkim_key /etc/opendkim/sms.private)
pool=$(conf_get pool /etc/mu300/sms-pool)
retry_interval=$retry_interval
retry_max=$retry_max
EOF
	mv "$tmp" "$CONF"
	chmod 600 "$CONF"
}

cmd_set() {
	enabled=$(conf_get enabled 1)
	from=$(conf_get from)
	to=$(conf_get to)
	retry_interval=$(conf_get retry_interval 60)
	retry_max=$(conf_get retry_max 8)

	for arg in "$@"; do
		key=${arg%%=*}
		val=${arg#*=}
		case $key in
			enabled)
				case $val in 0|1) enabled=$val ;; *) echo '{"ok":false,"error":"enabled 只能是 0 或 1"}'; return 1 ;; esac
				;;
			from)
				valid_email "$val" || { echo '{"ok":false,"error":"发件地址格式不正确"}'; return 1; }
				from=$val
				;;
			to)
				valid_email "$val" || { echo '{"ok":false,"error":"收件地址格式不正确"}'; return 1; }
				to=$val
				;;
			helo)
				;;
			retry_interval)
				echo "$val" | grep -Eq '^[0-9]+$' || { echo '{"ok":false,"error":"重试间隔必须是数字"}'; return 1; }
				[ "$val" -ge 15 ] && [ "$val" -le 3600 ] || { echo '{"ok":false,"error":"重试间隔需在 15 到 3600 秒之间"}'; return 1; }
				retry_interval=$val
				;;
			retry_max)
				echo "$val" | grep -Eq '^[0-9]+$' || { echo '{"ok":false,"error":"最大重试次数必须是数字"}'; return 1; }
				[ "$val" -ge 1 ] && [ "$val" -le 30 ] || { echo '{"ok":false,"error":"最大重试次数需在 1 到 30 之间"}'; return 1; }
				retry_max=$val
				;;
			*)
				echo '{"ok":false,"error":"不支持的参数"}'
				return 1
				;;
		esac
	done

	write_conf "$enabled" "$from" "$to" "$retry_interval" "$retry_max"
	/usr/share/sms-mail/l2tp-bind.sh >/dev/null 2>&1 || true
	echo '{"ok":true}'
}

cmd=${1:-status}
shift || true

case $cmd in
	status) cmd_status ;;
	set) cmd_set "$@" ;;
	test)
		if out=$(/usr/share/sms-mail/sms-forward.sh test 2>&1); then
			printf '{"ok":true,"result":%s}\n' "$(json_str "$out")"
		else
			printf '{"ok":false,"error":%s}\n' "$(json_str "$out")"
			exit 1
		fi
		;;
	resend)
		id=${1:-}
		echo "$id" | grep -Eq '^[0-9A-Za-z._-]+$' || { echo '{"ok":false,"error":"短信编号不正确"}'; exit 1; }
		if out=$(/usr/share/sms-mail/sms-forward.sh resend "$id" 2>&1); then
			printf '{"ok":true,"result":%s}\n' "$(json_str "$out")"
		else
			printf '{"ok":false,"error":%s}\n' "$(json_str "$out")"
			exit 1
		fi
		;;
	retry)
		/usr/share/sms-mail/sms-forward.sh retry >/dev/null 2>&1 || true
		echo '{"ok":true}'
		;;
	*)
		echo '{"ok":false,"error":"usage: status|set|test|resend|retry"}'
		exit 1
		;;
esac
