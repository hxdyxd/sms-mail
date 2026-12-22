'use strict';
'require view';
'require fs';
'require ui';
'require poll';

function trim(v) {
	return String(v == null ? '' : v).trim();
}

function dash(v) {
	return (v === undefined || v === null || v === '') ? '—' : v;
}

function execJson(args) {
	return fs.exec('/usr/share/sms-mail/sms-mail-ctl.sh', args || []).then(function(res) {
		var out = res;
		if (res && typeof res === 'object') {
			if (res.code !== undefined && res.code !== 0 && !res.stdout)
				throw new Error((res.stderr || ('操作失败，错误码 ' + res.code)).trim());
			out = res.stdout;
		}
		out = String(out || '').trim();
		if (!out)
			throw new Error('设备没有返回数据');
		return JSON.parse(out);
	});
}

function stateLabel(state) {
	switch (state) {
	case 'delivered': return '已送达';
	case 'legacy': return '旧记录已提交';
	case 'pending': return '排队中';
	case 'sending': return '正在发送';
	case 'retry': return '等待重试';
	case 'deferred': return '邮局暂存';
	case 'failed': return '失败';
	case 'missing': return '短信已不在';
	case 'new': return '未处理';
	default: return state || '未知';
	}
}

function stateClass(state) {
	if (state === 'delivered') return 'smsm-ok';
	if (state === 'failed' || state === 'missing') return 'smsm-err';
	if (state === 'legacy') return 'smsm-warn';
	return 'smsm-wait';
}

return view.extend({
	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	load: function() {
		return execJson([ 'status' ]);
	},

	render: function(data) {
		this.injectCss();
		this.root = E('div', { 'class': 'smsm' });
		this.paint(data || {});
		var self = this;
		poll.add(function() {
			if (self.busy) return Promise.resolve();
			return execJson([ 'status' ]).then(function(st) {
				if (st && st.ok) self.paint(st, true);
			}).catch(function() {});
		}, 5);
		return this.root;
	},

	injectCss: function() {
		if (document.getElementById('smsm-css')) return;
		document.head.appendChild(E('style', { 'id': 'smsm-css' }, [
			'.smsm{max-width:1080px}',
			'.smsm h2{margin:0 0 8px}',
			'.smsm-muted{color:#667;font-size:.9rem}',
			'.smsm-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:10px;margin:14px 0}',
			'.smsm-card{border:1px solid #d7dde5;border-radius:10px;padding:12px 14px;background:#fff}',
			'.smsm-card .k{font-size:.78rem;color:#667}',
			'.smsm-card .v{font-size:1.05rem;margin-top:4px;word-break:break-all}',
			'.smsm-ok{color:#0a7a32}',
			'.smsm-err{color:#b42318}',
			'.smsm-warn{color:#9a6700}',
			'.smsm-wait{color:#175cd3}',
			'.smsm-sec{margin:22px 0}',
			'.smsm-sec h3{margin:0 0 10px}',
			'.smsm-form{display:grid;grid-template-columns:160px 1fr;gap:8px 12px;align-items:center;max-width:640px}',
			'.smsm-form label{font-size:.9rem}',
			'.smsm-actions{display:flex;gap:8px;flex-wrap:wrap;margin-top:12px}',
			'.smsm table{width:100%;border-collapse:collapse}',
			'.smsm th,.smsm td{border-bottom:1px solid #e6ebf0;padding:8px 6px;text-align:left;vertical-align:top;font-size:.9rem}',
			'.smsm th{color:#556;font-weight:600}',
			'.smsm-note{background:#f6f8fb;border-radius:8px;padding:10px 12px;margin:10px 0}'
		].join('')));
	},

	card: function(label, value, cls) {
		return E('div', { 'class': 'smsm-card' }, [
			E('div', { 'class': 'k' }, [ label ]),
			E('div', { 'class': 'v' + (cls ? ' ' + cls : '') }, [ dash(value) ])
		]);
	},

	paint: function(st, keepForm) {
		var self = this;
		var formVals = keepForm ? this.readForm() : null;
		this.root.innerHTML = '';
		this.data = st;

		var healthy = st.enabled && st.running && st.postfix && st.opendkim && st.l2tp_ip;
		this.root.appendChild(E('h2', {}, '短信邮件转发'));
		this.root.appendChild(E('p', { 'class': 'smsm-muted' },
			'收到短信后，用本机 SMTP 发到指定邮箱。只有对方收下，才会记为成功。'));

		this.root.appendChild(E('div', { 'class': 'smsm-grid' }, [
			this.card('转发', st.enabled ? '已启用' : '已停用', st.enabled ? 'smsm-ok' : 'smsm-warn'),
			this.card('运行', healthy ? '正常' : '需要检查', healthy ? 'smsm-ok' : 'smsm-err'),
			this.card('本机号码', st.msisdn),
			this.card('发信地址', st.l2tp_ip || 'L2TP 未就绪', st.l2tp_ip ? 'smsm-ok' : 'smsm-err'),
			this.card('排队', String(st.queued || 0)),
			this.card('最近更新', st.time)
		]));

		this.root.appendChild(E('div', { 'class': 'smsm-note' }, [
			'服务状态：后台进程 ' + (st.running ? '在运行' : '未运行') +
			'，Postfix ' + (st.postfix ? '正常' : '未运行') +
			'，DKIM ' + (st.opendkim ? '正常' : '未运行') +
			'。Gmail 有时会把新发件人放进垃圾邮件，收到后可标成“不是垃圾邮件”。'
		]));

		var vals = formVals || st;
		var form = E('div', { 'class': 'smsm-sec' }, [
			E('h3', {}, '核心参数'),
			E('div', { 'class': 'smsm-form' }, [
				E('label', {}, '启用转发'),
				E('input', { 'type': 'checkbox', 'id': 'smsm-enabled', 'checked': vals.enabled ? '' : null }),
				E('label', {}, '发件地址'),
				E('input', { 'class': 'cbi-input-text', 'id': 'smsm-from', 'style': 'width:100%', 'value': vals.from || '' }),
				E('label', {}, '收件地址'),
				E('input', { 'class': 'cbi-input-text', 'id': 'smsm-to', 'style': 'width:100%', 'value': vals.to || '' }),
				E('label', {}, 'HELO 主机名'),
				E('input', { 'class': 'cbi-input-text', 'id': 'smsm-helo', 'style': 'width:100%', 'value': vals.helo || '', 'readonly': 'readonly' }),
				E('label', {}, '重试间隔（秒）'),
				E('input', { 'class': 'cbi-input-text', 'id': 'smsm-retry-interval', 'style': 'width:100%', 'value': String(vals.retry_interval || 60) }),
				E('label', {}, '最大重试次数'),
				E('input', { 'class': 'cbi-input-text', 'id': 'smsm-retry-max', 'style': 'width:100%', 'value': String(vals.retry_max || 8) })
			]),
			E('div', { 'class': 'smsm-actions' }, [
				E('button', {
					'class': 'btn cbi-button-positive',
					'disabled': this.busy ? 'disabled' : null,
					'click': function() { self.save(); }
				}, '保存参数'),
				E('button', {
					'class': 'btn cbi-button-action',
					'disabled': this.busy ? 'disabled' : null,
					'click': function() { self.sendTest(); }
				}, '发送测试邮件'),
				E('button', {
					'class': 'btn',
					'disabled': this.busy ? 'disabled' : null,
					'click': function() { self.retryNow(); }
				}, '立即重试失败项')
			])
		]);
		this.root.appendChild(form);

		var rows = (st.messages || []).slice().reverse();
		var table = E('table', {}, [
			E('tr', {}, [
				E('th', {}, '编号'),
				E('th', {}, '来自'),
				E('th', {}, '时间'),
				E('th', {}, '内容'),
				E('th', {}, '转发'),
				E('th', {}, '')
			])
		]);
		if (!rows.length) {
			table.appendChild(E('tr', {}, [ E('td', { 'colspan': '6', 'class': 'smsm-muted' }, '还没有收到短信') ]));
		} else {
			rows.forEach(function(msg) {
				table.appendChild(E('tr', {}, [
					E('td', {}, msg.id),
					E('td', {}, dash(msg.from)),
					E('td', {}, dash(msg.time)),
					E('td', {}, [
						E('div', {}, msg.title || '短信'),
						E('div', { 'class': 'smsm-muted' }, msg.preview || '')
					]),
					E('td', { 'class': stateClass(msg.state) }, [
						E('div', {}, stateLabel(msg.state)),
						msg.attempts ? E('div', { 'class': 'smsm-muted' }, '尝试 ' + msg.attempts + ' 次') : '',
						msg.error ? E('div', { 'class': 'smsm-muted' }, msg.error) : ''
					]),
					E('td', {}, [
						E('button', {
							'class': 'btn',
							'disabled': self.busy ? 'disabled' : null,
							'click': function() { self.resend(msg.id); }
						}, '重发')
					])
				]));
			});
		}
		this.root.appendChild(E('div', { 'class': 'smsm-sec' }, [
			E('h3', {}, '短信转发记录'),
			table
		]));

		var events = (st.events || []).slice().reverse();
		var log = E('table', {}, [
			E('tr', {}, [
				E('th', {}, '时间'),
				E('th', {}, '编号'),
				E('th', {}, '结果'),
				E('th', {}, '详情')
			])
		]);
		if (!events.length) {
			log.appendChild(E('tr', {}, [ E('td', { 'colspan': '4', 'class': 'smsm-muted' }, '还没有转发日志') ]));
		} else {
			events.forEach(function(ev) {
				log.appendChild(E('tr', {}, [
					E('td', {}, dash(ev.time)),
					E('td', {}, dash(ev.id)),
					E('td', { 'class': ev.result === 'ok' || ev.result === 'sent' ? 'smsm-ok' : (ev.result === 'fail' ? 'smsm-err' : 'smsm-wait') }, dash(ev.result)),
					E('td', {}, dash(ev.detail))
				]));
			});
		}
		this.root.appendChild(E('div', { 'class': 'smsm-sec' }, [
			E('h3', {}, '最近事件'),
			log
		]));
	},

	fillForm: function(st) {
		var enabled = document.getElementById('smsm-enabled');
		if (!enabled) return;
		enabled.checked = !!st.enabled;
		document.getElementById('smsm-from').value = st.from || '';
		document.getElementById('smsm-to').value = st.to || '';
		document.getElementById('smsm-helo').value = st.helo || '';
		document.getElementById('smsm-retry-interval').value = st.retry_interval || 60;
		document.getElementById('smsm-retry-max').value = st.retry_max || 8;
	},

	readForm: function() {
		if (!document.getElementById('smsm-from')) return null;
		return {
			enabled: document.getElementById('smsm-enabled').checked,
			from: document.getElementById('smsm-from').value,
			to: document.getElementById('smsm-to').value,
			helo: document.getElementById('smsm-helo').value,
			retry_interval: document.getElementById('smsm-retry-interval').value,
			retry_max: document.getElementById('smsm-retry-max').value
		};
	},

	setBusy: function(busy) {
		this.busy = busy;
	},

	refresh: function() {
		var self = this;
		return execJson([ 'status' ]).then(function(st) { self.paint(st); });
	},

	save: function() {
		var self = this;
		var f = this.readForm();
		this.setBusy(true);
		return execJson([
			'set',
			'enabled=' + (f.enabled ? '1' : '0'),
			'from=' + trim(f.from),
			'to=' + trim(f.to),
			'retry_interval=' + trim(f.retry_interval),
			'retry_max=' + trim(f.retry_max)
		]).then(function(res) {
			if (!res.ok) throw new Error(res.error || '保存失败');
			ui.addNotification(null, E('p', {}, '参数已保存'), 'info');
			return self.refresh();
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, err.message || String(err)), 'danger');
		}).then(function() { self.setBusy(false); });
	},

	sendTest: function() {
		var self = this;
		this.setBusy(true);
		ui.showModal('正在发送测试邮件', [ E('p', { 'class': 'spinning' }, '正在等待对方收下这封信…') ]);
		return execJson([ 'test' ]).then(function(res) {
			ui.hideModal();
			if (!res.ok) throw new Error(res.error || '测试失败');
			ui.addNotification(null, E('p', {}, '测试邮件已送达：' + (res.result || '')), 'info');
			return self.refresh();
		}).catch(function(err) {
			ui.hideModal();
			ui.addNotification(null, E('p', {}, err.message || String(err)), 'danger');
		}).then(function() { self.setBusy(false); });
	},

	retryNow: function() {
		var self = this;
		this.setBusy(true);
		return execJson([ 'retry' ]).then(function() {
			ui.addNotification(null, E('p', {}, '已开始重试'), 'info');
			return self.refresh();
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, err.message || String(err)), 'danger');
		}).then(function() { self.setBusy(false); });
	},

	resend: function(id) {
		var self = this;
		this.setBusy(true);
		ui.showModal('正在重发 ' + id, [ E('p', { 'class': 'spinning' }, '正在等待对方收下这封信…') ]);
		return execJson([ 'resend', id ]).then(function(res) {
			ui.hideModal();
			if (!res.ok) throw new Error(res.error || '重发失败');
			ui.addNotification(null, E('p', {}, id + ' 已重新提交'), 'info');
			return self.refresh();
		}).catch(function(err) {
			ui.hideModal();
			ui.addNotification(null, E('p', {}, err.message || String(err)), 'danger');
		}).then(function() { self.setBusy(false); });
	}
});
