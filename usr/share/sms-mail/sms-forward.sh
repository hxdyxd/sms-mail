#!/bin/sh
# Forward newly received SMS to email with full metadata.
# Delivery is confirmed from Postfix before a message is marked done.
# A lock keeps the SMS hook and the background scanner from sending twice.

set -u
export PATH="/opt/mu300/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
export LC_ALL=C

. /usr/share/sms-mail/sms-mail-common.sh
STATE=${SMS_MAIL_STATE:-/etc/sms-mail}
RUN=${SMS_MAIL_RUN:-/run/sms-mail}
SEEN=$STATE/seen
QUEUE=$STATE/queue
LOG=$STATE/log
JOBS=$STATE/jobs
LOCK=$RUN/lock
POOL_DEFAULT=/etc/mu300/sms-pool

mkdir -p "$STATE" "$RUN" "$JOBS"
touch "$SEEN" "$QUEUE" "$LOG"

enabled() {
	[ "$(conf_get enabled 1)" = 1 ]
}

pool_dir() {
	conf_get pool "$POOL_DEFAULT"
}

rfc2047() {
	printf '%s' "$1" | openssl base64 -A | awk '{ printf "=?UTF-8?B?%s?=", $0 }'
}

msisdn() {
	num=$(ubus call mu300dash status 2>/dev/null | jsonfilter -e '@.msisdn' 2>/dev/null)
	[ -n "$num" ] && { echo "$num"; return; }
	num=$(ubus call mu300dash status 2>/dev/null | jsonfilter -e '@.cell.msisdn' 2>/dev/null)
	[ -n "$num" ] && { echo "$num"; return; }
	echo "未知"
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

already_seen() {
	grep -qx "$1" "$SEEN" 2>/dev/null
}

mark_seen() {
	already_seen "$1" && return 0
	echo "$1" >> "$SEEN"
}

job_file() {
	echo "$JOBS/$1"
}

job_get() {
	id=$1
	key=$2
	def=${3:-}
	f=$(job_file "$id")
	[ -r "$f" ] || { echo "$def"; return; }
	val=$(awk -F= -v k="$key" '$1==k { print substr($0, length(k)+2); exit }' "$f")
	[ -n "$val" ] && echo "$val" || echo "$def"
}

job_set() {
	id=$1
	shift
	f=$(job_file "$id")
	tmp=$f.tmp.$$
	[ -r "$f" ] && cat "$f" > "$tmp" || : > "$tmp"
	for pair in "$@"; do
		key=${pair%%=*}
		val=${pair#*=}
		awk -F= -v k="$key" '$1!=k { print }' "$tmp" > "$tmp.2"
		printf '%s=%s\n' "$key" "$val" >> "$tmp.2"
		mv "$tmp.2" "$tmp"
	done
	printf 'updated=%s\n' "$(date +%s)" >> "$tmp"
	awk -F= '
		{ line[NR]=$0; key[NR]=$1 }
		END {
			for (i=1; i<=NR; i++) {
				keep=1
				for (j=i+1; j<=NR; j++) if (key[j]==key[i]) keep=0
				if (keep) print line[i]
			}
		}
	' "$tmp" > "$f"
	rm -f "$tmp"
}

log_event() {
	id=$1
	result=$2
	detail=$3
	printf '%s\t%s\temail\t%s\t%s\n' "$(date +%s)" "$id" "$result" "$detail" >> "$LOG"
	# Keep the event log bounded.
	tail -n 300 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
}

with_lock() {
	mkdir -p "$RUN"
	# FD 9 stays open for the rest of this process.
	exec 9>"$LOCK"
	flock -x 9
}

queue_has() {
	grep -qx "$1" "$QUEUE" 2>/dev/null
}

queue_add() {
	id=$1
	queue_has "$id" && return 0
	echo "$id" >> "$QUEUE"
}

queue_del() {
	id=$1
	grep -vx "$id" "$QUEUE" > "$QUEUE.tmp" 2>/dev/null || : > "$QUEUE.tmp"
	mv "$QUEUE.tmp" "$QUEUE"
}

enqueue() {
	id=$1
	[ -n "$id" ] || return 0
	already_seen "$id" && return 0
	[ "$(job_get "$id" state)" = delivered ] && return 0
	queue_add "$id"
	[ -n "$(job_get "$id" state)" ] || job_set "$id" "state=pending" "attempts=0"
}

seed_existing() {
	[ -f "$STATE/seeded" ] && return 0
	msgdir="$(pool_dir)/msg"
	if [ -d "$msgdir" ]; then
		for f in "$msgdir"/*; do
			[ -f "$f" ] || continue
			mark_seen "$(basename "$f")"
		done
	fi
	touch "$STATE/seeded"
}

scan_pool() {
	msgdir="$(pool_dir)/msg"
	[ -d "$msgdir" ] || return 0
	for f in "$msgdir"/*; do
		[ -f "$f" ] || continue
		id=$(basename "$f")
		dir=$(msg_field "$f" dir)
		[ "$dir" = mt ] || { mark_seen "$id"; continue; }
		enqueue "$id"
	done
}

find_qid() {
	msgid=$1
	logread 2>/dev/null | awk -v mid="message-id=<$msgid>" '
		index($0, mid) && /postfix\/cleanup/ {
			for (i=1; i<=NF; i++) if ($i ~ /^[A-F0-9]+:$/) { q=$i; sub(/:$/, "", q) }
		}
		END { if (q) print q }
	'
}

smtp_status() {
	qid=$1
	logread 2>/dev/null | awk -v q="$qid:" '
		index($0, q) && /postfix\/smtp/ && /status=/ {
			if (match($0, /status=[a-z]+/)) {
				st=substr($0, RSTART+7, RLENGTH-7)
			}
			line=$0
		}
		END {
			if (st) print st
			else print ""
		}
	'
}

smtp_detail() {
	qid=$1
	logread 2>/dev/null | awk -v q="$qid:" '
		index($0, q) && /postfix\/smtp/ && /status=/ { line=$0 }
		END { print line }
	' | sed 's/^.*status=/status=/'
}

in_mailq() {
	qid=$1
	mailq 2>/dev/null | grep -q "^$qid"
}

wait_qid() {
	msgid=$1
	qid=""
	i=0
	while [ $i -lt 20 ]; do
		qid=$(find_qid "$msgid")
		[ -n "$qid" ] && { echo "$qid"; return 0; }
		i=$((i+1))
		sleep 1
	done
	return 1
}

wait_delivery() {
	qid=$1
	i=0
	while [ $i -lt 40 ]; do
		st=$(smtp_status "$qid")
		case $st in
			sent) echo sent; return 0 ;;
			bounced) echo bounced; return 1 ;;
		esac
		if ! in_mailq "$qid"; then
			st=$(smtp_status "$qid")
			case $st in
				sent) echo sent; return 0 ;;
				bounced) echo bounced; return 1 ;;
			esac
		fi
		i=$((i+1))
		sleep 1
	done
	if in_mailq "$qid"; then
		echo deferred
		return 2
	fi
	st=$(smtp_status "$qid")
	[ -n "$st" ] && { echo "$st"; [ "$st" = sent ] && return 0; return 1; }
	echo unknown
	return 2
}

retry_delay() {
	attempts=$1
	base=$(conf_get retry_interval 60)
	delay=$base
	n=1
	while [ "$n" -lt "$attempts" ] && [ "$delay" -lt 900 ]; do
		delay=$((delay * 2))
		n=$((n+1))
	done
	[ "$delay" -gt 900 ] && delay=900
	echo "$delay"
}

build_and_send() {
	id=$1
	msgid=$2
	file="$(pool_dir)/msg/$id"
	from_num=$(msg_field "$file" from)
	scts=$(msg_field "$file" scts)
	received=$(msg_field "$file" received)
	coding=$(msg_field "$file" coding)
	status=$(msg_field "$file" status)
	incomplete=$(msg_field "$file" incomplete)
	text=$(msg_body "$file")
	to_num=$(msisdn)
	title=$(sms_title "$text")
	[ -n "$title" ] || title="短信"
	[ -n "$from_num" ] || from_num="未知"
	[ -n "$scts" ] || scts="未知"
	if [ -n "$received" ]; then
		recv_human=$(date -d "@$received" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -D %s -d "$received" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$received")
	else
		recv_human="未知"
	fi

	from_addr=$(conf_get from)
	to_addr=$(conf_get to)
	[ -n "$from_addr" ] && [ -n "$to_addr" ] || return 1
	device=$(cat /proc/sys/kernel/hostname 2>/dev/null || echo unknown)
	slot=$(cat /run/mu300/sim-slot 2>/dev/null || echo 0)
	subject="[短信] ${title} | ${from_num} → ${to_num} | ${scts}"

	{
		printf 'From: %s <%s>\n' "$(rfc2047 "短信转发")" "$from_addr"
		printf 'To: %s\n' "$to_addr"
		printf 'Subject: %s\n' "$(rfc2047 "$subject")"
		printf 'Date: %s\n' "$(date -R 2>/dev/null || date '+%a, %d %b %Y %H:%M:%S %z')"
		printf 'Message-ID: <%s>\n' "$msgid"
		printf 'MIME-Version: 1.0\n'
		printf 'Content-Type: text/plain; charset=UTF-8\n'
		printf 'Content-Transfer-Encoding: 8bit\n'
		printf 'X-SMS-ID: %s\n' "$id"
		printf 'X-SMS-From: %s\n' "$from_num"
		printf 'X-SMS-To: %s\n' "$to_num"
		printf '\n'
		printf '标题: %s\n' "$title"
		printf '发件号码: %s\n' "$from_num"
		printf '收件手机号: %s\n' "$to_num"
		printf '短信时间: %s\n' "$scts"
		printf '设备收到时间: %s\n' "$recv_human"
		printf '设备: %s\n' "$device"
		printf 'SIM 卡槽: %s\n' "$slot"
		printf '短信编号: %s\n' "$id"
		printf '编码: %s\n' "${coding:-未知}"
		printf '状态: %s\n' "${status:-未知}"
		[ -n "$incomplete" ] && printf '完整性: %s\n' "$incomplete"
		printf '\n'
		printf '完整内容:\n'
		printf '%s\n' "$text"
	} | sendmail -f "$from_addr" -- "$to_addr"
}

finish_delivery() {
	id=$1
	qid=$2
	result=$(wait_delivery "$qid")
	detail=$(smtp_detail "$qid")
	[ -n "$detail" ] || detail=$result
	case $result in
		sent)
			mark_seen "$id"
			queue_del "$id"
			job_set "$id" "state=delivered" "qid=$qid" "last_error="
			log_event "$id" ok "delivered $qid"
			logger -t sms-mail "delivered SMS $id as $qid"
			return 0
			;;
		bounced)
			attempts=$(job_get "$id" attempts 0)
			max=$(conf_get retry_max 8)
			delay=$(retry_delay "$attempts")
			next=$(( $(date +%s) + delay ))
			if [ "$attempts" -ge "$max" ]; then
				job_set "$id" "state=failed" "qid=$qid" "next_retry=0" "last_error=$detail"
				log_event "$id" fail "bounced, retries exhausted: $detail"
			else
				job_set "$id" "state=retry" "qid=$qid" "next_retry=$next" "last_error=$detail"
				queue_add "$id"
				log_event "$id" fail "bounced, retry in ${delay}s: $detail"
			fi
			logger -t sms-mail "SMS $id bounced: $detail"
			return 1
			;;
		*)
			job_set "$id" "state=deferred" "qid=$qid" "last_error=$detail"
			queue_add "$id"
			log_event "$id" wait "queued $qid $result"
			logger -t sms-mail "SMS $id still in Postfix queue as $qid ($result)"
			return 1
			;;
	esac
}

send_one() {
	id=$1
	file="$(pool_dir)/msg/$id"
	[ -f "$file" ] || { mark_seen "$id"; queue_del "$id"; job_set "$id" "state=missing"; return 0; }

	dir=$(msg_field "$file" dir)
	[ "$dir" = mt ] || { mark_seen "$id"; queue_del "$id"; return 0; }

	already_seen "$id" && { queue_del "$id"; return 0; }
	[ "$(job_get "$id" state)" = delivered ] && { mark_seen "$id"; queue_del "$id"; return 0; }

	# If Postfix still owns a previous submission, wait for that result.
	old_qid=$(job_get "$id" qid)
	if [ -n "$old_qid" ] && in_mailq "$old_qid"; then
		finish_delivery "$id" "$old_qid"
		return $?
	fi
	if [ -n "$old_qid" ]; then
		st=$(smtp_status "$old_qid")
		if [ "$st" = sent ]; then
			mark_seen "$id"
			queue_del "$id"
			job_set "$id" "state=delivered" "last_error="
			log_event "$id" ok "delivered $old_qid"
			return 0
		fi
	fi

	now=$(date +%s)
	next=$(job_get "$id" next_retry 0)
	[ -n "$next" ] || next=0
	if [ "$next" -gt "$now" ]; then
		return 1
	fi

	if ! /usr/share/sms-mail/l2tp-bind.sh >/dev/null; then
		job_set "$id" "state=retry" "next_retry=$((now+30))" "last_error=sending IP or PTR unavailable"
		log_event "$id" wait "sending IP or PTR unavailable"
		return 1
	fi

	from_addr=$(conf_get from)
	domain=${from_addr#*@}
	[ -n "$domain" ] && [ "$domain" != "$from_addr" ] || {
		job_set "$id" "state=retry" "next_retry=$((now+30))" "last_error=from address is not configured"
		log_event "$id" fail "from address is not configured"
		return 1
	}

	attempts=$(job_get "$id" attempts 0)
	attempts=$((attempts+1))
	msgid="sms-${id}-${now}@${domain}"
	job_set "$id" "state=sending" "attempts=$attempts" "msgid=$msgid" "qid="
	log_event "$id" wait "submitting attempt $attempts"

	if ! build_and_send "$id" "$msgid"; then
		delay=$(retry_delay "$attempts")
		job_set "$id" "state=retry" "next_retry=$((now+delay))" "last_error=sendmail failed"
		log_event "$id" fail "sendmail failed"
		return 1
	fi

	qid=$(wait_qid "$msgid") || {
		job_set "$id" "state=retry" "next_retry=$((now+30))" "last_error=Postfix did not accept the message"
		log_event "$id" fail "no queue id for $msgid"
		return 1
	}
	job_set "$id" "qid=$qid"
	finish_delivery "$id" "$qid"
}

flush_queue() {
	enabled || return 0
	[ -s "$QUEUE" ] || return 0
	tmp=$RUN/queue.$$
	: > "$tmp"
	while IFS= read -r id || [ -n "$id" ]; do
		[ -n "$id" ] || continue
		already_seen "$id" && continue
		if ! send_one "$id"; then
			echo "$id" >> "$tmp"
		fi
	done < "$QUEUE"
	mv "$tmp" "$QUEUE"
}

send_test() {
	from_addr=$(conf_get from)
	to_addr=$(conf_get to)
	[ -n "$from_addr" ] && [ -n "$to_addr" ] || { echo "from/to is not configured" >&2; return 1; }
	to_num=$(msisdn)
	now=$(date '+%Y-%m-%d %H:%M:%S')
	stamp=$(date +%s)
	msgid="sms-test-${stamp}@${from_addr#*@}"
	if ! /usr/share/sms-mail/l2tp-bind.sh >/dev/null; then
		echo "sending IP or PTR unavailable" >&2
		return 1
	fi
	subject="[短信] 转发测试 | 10000 → ${to_num} | ${now}"
	{
		printf 'From: %s <%s>\n' "$(rfc2047 "短信转发")" "$from_addr"
		printf 'To: %s\n' "$to_addr"
		printf 'Subject: %s\n' "$(rfc2047 "$subject")"
		printf 'Date: %s\n' "$(date -R 2>/dev/null || date '+%a, %d %b %Y %H:%M:%S %z')"
		printf 'Message-ID: <%s>\n' "$msgid"
		printf 'MIME-Version: 1.0\n'
		printf 'Content-Type: text/plain; charset=UTF-8\n'
		printf 'Content-Transfer-Encoding: 8bit\n'
		printf '\n'
		printf '标题: 转发测试\n'
		printf '发件号码: 10000\n'
		printf '收件手机号: %s\n' "$to_num"
		printf '短信时间: %s\n' "$now"
		printf '设备收到时间: %s\n' "$now"
		printf '设备: %s\n' "$(cat /proc/sys/kernel/hostname)"
		printf 'SIM 卡槽: %s\n' "$(cat /run/mu300/sim-slot 2>/dev/null || echo 0)"
		printf '短信编号: test\n'
		printf '\n'
		printf '完整内容:\n'
		printf '这是一封短信转发测试邮件，用来确认本机 SMTP 和字段是否完整。\n'
	} | sendmail -f "$from_addr" -- "$to_addr" || return 1
	qid=$(wait_qid "$msgid") || { echo "Postfix did not accept the test message" >&2; return 1; }
	result=$(wait_delivery "$qid")
	detail=$(smtp_detail "$qid")
	log_event test "$result" "$detail"
	echo "$result $qid $detail"
	[ "$result" = sent ]
}

cmd=${1:-run}

case $cmd in
	enqueue)
		shift
		with_lock
		for id in "$@"; do
			enqueue "$id"
		done
		flush_queue
		;;
	hook)
		with_lock
		enqueue "${SMS_ID:-}"
		;;
	scan)
		with_lock
		seed_existing
		scan_pool
		flush_queue
		;;
	run)
		with_lock
		seed_existing
		# Release the lock between loops so the hook can enqueue quickly.
		flock -u 9
		while true; do
			with_lock
			scan_pool
			flush_queue
			flock -u 9
			sleep 2
		done
		;;
	test)
		with_lock
		send_test
		;;
	resend)
		id=${2:-}
		[ -n "$id" ] || { echo "usage: $0 resend SMS_ID" >&2; exit 1; }
		with_lock
		grep -vx "$id" "$SEEN" > "$SEEN.tmp" 2>/dev/null || : > "$SEEN.tmp"
		mv "$SEEN.tmp" "$SEEN"
		job_set "$id" "state=pending" "next_retry=0" "qid=" "last_error="
		queue_add "$id"
		flush_queue
		;;
	retry)
		with_lock
		# Make every unfinished job eligible immediately.
		for f in "$JOBS"/*; do
			[ -f "$f" ] || continue
			id=$(basename "$f")
			[ "$(job_get "$id" state)" = delivered ] && continue
			already_seen "$id" && continue
			job_set "$id" "next_retry=0"
			queue_add "$id"
		done
		flush_queue
		;;
	status)
		echo "enabled $(conf_get enabled 1)"
		echo "from $(conf_get from)"
		echo "to $(conf_get to)"
		echo "msisdn $(msisdn)"
		echo "queued $(wc -l < "$QUEUE" | tr -d ' ')"
		echo "seen $(wc -l < "$SEEN" | tr -d ' ')"
		/usr/share/sms-mail/l2tp-bind.sh || true
		;;
	*)
		echo "usage: $0 enqueue|hook|scan|run|test|resend|retry|status" >&2
		exit 1
		;;
esac
