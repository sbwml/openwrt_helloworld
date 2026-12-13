/*
 * SPDX-License-Identifier: GPL-2.0-only
 *
 * Copyright (C) 2023 ImmortalWrt.org
 */

import { mkstemp } from 'fs';
import { urldecode_params } from 'luci.http';

/* Global variables start */
export const HP_DIR = '/etc/homeproxy';
export const RUN_DIR = '/var/run/homeproxy';
/* Global variables end */

/* Utilities start */
/* Kanged from luci-app-commands */
export function shellQuote(s) {
	return `'${replace(s, "'", "'\\''")}'`;
};

export function isBinary(str) {
	for (let off = 0, byte = ord(str); off < length(str); byte = ord(str, ++off))
		if (byte <= 8 || (byte >= 14 && byte <= 31))
			return true;

	return false;
};

export function executeCommand(...args) {
	let outfd = mkstemp();
	let errfd = mkstemp();

	const exitcode = system(`${join(' ', args)} >&${outfd.fileno()} 2>&${errfd.fileno()}`);

	outfd.seek(0);
	errfd.seek(0);

	const stdout = outfd.read(1024 * 512) ?? '';
	const stderr = errfd.read(1024 * 512) ?? '';

	outfd.close();
	errfd.close();

	const binary = isBinary(stdout);

	return {
		command: join(' ', args),
		stdout: binary ? null : stdout,
		stderr,
		exitcode,
		binary
	};
};

export function getTime(epoch) {
	const local_time = localtime(epoch);
	return replace(replace(sprintf(
		'%d-%2d-%2d@%2d:%2d:%2d',
		local_time.year,
		local_time.mon,
		local_time.mday,
		local_time.hour,
		local_time.min,
		local_time.sec
	), ' ', '0'), '@', ' ');

};

export function wGET(url, ua) {
	if (!url || type(url) !== 'string')
		return null;

	if (!ua)
		ua = 'Wget/1.21 (HomeProxy, like v2rayN)';

	const output = executeCommand(`/usr/bin/wget -qO- --user-agent ${shellQuote(ua)} --timeout=10 ${shellQuote(url)}`) || {};
	return trim(output.stdout);
};
/* Utilities end */

/* String helper start */
export function isEmpty(res) {
	return !res || res === 'nil' || (type(res) in ['array', 'object'] && length(res) === 0);
};

export function strToBool(str) {
	return (str === '1') || null;
};

export function strToInt(str) {
	return !isEmpty(str) ? (int(str) || null) : null;
};

export function strToTime(str) {
	return !isEmpty(str) ? (str + 's') : null;
};

export function removeBlankAttrs(res) {
	let content;

	if (type(res) === 'object') {
		content = {};
		map(keys(res), (k) => {
			if (type(res[k]) in ['array', 'object'])
				content[k] = removeBlankAttrs(res[k]);
			else if (res[k] !== null && res[k] !== '')
				content[k] = res[k];
		});
	} else if (type(res) === 'array') {
		content = [];
		map(res, (k, i) => {
			if (type(k) in ['array', 'object'])
				push(content, removeBlankAttrs(k));
			else if (k !== null && k !== '')
				push(content, k);
		});
	} else
		return res;

	return content;
};

export function validateHostname(hostname) {
	return (match(hostname, /^[a-zA-Z0-9_]+$/) != null ||
		(match(hostname, /^[a-zA-Z0-9_][a-zA-Z0-9_%-.]*[a-zA-Z0-9]$/) &&
			match(hostname, /[^0-9.]/)));
};

export function validation(datatype, data) {
	if (!datatype || !data)
		return null;

	const ret = system(`/sbin/validate_data ${shellQuote(datatype)} ${shellQuote(data)} 2>/dev/null`);
	return (ret === 0);
};
/* String helper end */

/* String parser start */
export function decodeBase64Str(str) {
	if (isEmpty(str))
		return null;

	str = trim(str);
	str = replace(str, '_', '/');
	str = replace(str, '-', '+');

	const padding = length(str) % 4;
	if (padding)
		str = str + substr('====', padding);

	return b64dec(str);
};

export function parseURL(url) {
	if (type(url) !== 'string')
		return null;

	const services = {
		http: '80',
		https: '443'
	};

	const objurl = {};

	objurl.href = url;

	url = replace(url, /#(.+)$/, (_, val) => {
		objurl.hash = val;
		return '';
	});

	url = replace(url, /^(\w[A-Za-z0-9\+\-\.]+):/, (_, val) => {
		objurl.protocol = val;
		return '';
	});

	url = replace(url, /\?(.+)/, (_, val) => {
		objurl.search = val;
		objurl.searchParams = urldecode_params(val);
		return '';
	});

	url = replace(url, /^\/\/([^\/]+)/, (_, val) => {
		val = replace(val, /^([^@]+)@/, (_, val) => {
			objurl.userinfo = val;
			return '';
		});

		val = replace(val, /:(\d+)$/, (_, val) => {
			objurl.port = val;
			return '';
		});

		if (validation('ip4addr', val) ||
		    validation('ip6addr', replace(val, /\[|\]/g, '')) ||
		    validation('hostname', val))
			objurl.hostname = val;

		return '';
	});

	objurl.pathname = url || '/';

	if (!objurl.protocol || !objurl.hostname)
		return null;

	if (objurl.userinfo) {
		objurl.userinfo = replace(objurl.userinfo, /:(.+)$/, (_, val) => {
			objurl.password = val;
			return '';
		});

		if (match(objurl.userinfo, /^([A-Za-z0-9\+\-\_\.]|%[A-Za-z0-9]{2})+$/)) {
			objurl.username = objurl.userinfo;
			delete objurl.userinfo;
		} else {
			delete objurl.userinfo;
			delete objurl.password;
		}
	};

	if (!objurl.port)
		objurl.port = services[objurl.protocol];

	objurl.host = objurl.hostname + (objurl.port ? `:${objurl.port}` : '');
	objurl.origin = `${objurl.protocol}://${objurl.host}`;

	return objurl;
};
/* String parser end */

/* LAN node rules helper start */
function toArray(val) {
	if (type(val) === 'array')
		return filter(val, (v) => !isEmpty(v));
	return !isEmpty(val) ? [val] : [];
}

export function collectLanNodeRules(uci, uciconfig) {
	const empty = { rules: [], mac_groups: [], all_ipv4: [], all_ipv6: [], all_mac: [] };
	const routing_mode = uci.get(uciconfig, 'config', 'routing_mode') || 'bypass_mainland_china';
	if (!(routing_mode in ['gfwlist', 'bypass_mainland_china', 'proxy_mainland_china']))
		return empty;

	const main_node = uci.get(uciconfig, 'config', 'main_node') || 'nil';
	if (isEmpty(main_node))
		return empty;

	const main_udp_node = uci.get(uciconfig, 'config', 'main_udp_node') || 'nil',
	      dedicated_udp_node = !isEmpty(main_udp_node) && !(main_udp_node in ['same', main_node]),
	      proxy_mode = uci.get(uciconfig, 'config', 'proxy_mode') || 'redirect_tproxy',
	      ipv6_support = uci.get(uciconfig, 'config', 'ipv6_support') || '0';

	const need_redirect = match(proxy_mode, /redirect/) != null,
	      need_tproxy = match(proxy_mode, /tproxy/) != null && main_udp_node !== 'nil';

	const used_ports = {};
	for (let opt in ['mixed_port', 'redirect_port', 'tproxy_port', 'dns_port']) {
		let p = strToInt(uci.get(uciconfig, 'infra', opt));
		if (p)
			used_ports['' + p] = true;
	}
	uci.foreach(uciconfig, 'server', (s) => {
		let p = strToInt(s.port);
		if (p)
			used_ports['' + p] = true;
	});

	let next_port = 5340;
	const allocPort = () => {
		while (used_ports['' + next_port])
			next_port++;
		used_ports['' + next_port] = true;
		return next_port++;
	};

	const isValidNode = (nid) => {
		if (isEmpty(nid) || nid === 'urltest')
			return false;
		const ncfg = uci.get_all(uciconfig, nid);
		return (type(ncfg) === 'object' && !isEmpty(ncfg.type));
	};

	const rules = [],
	      mac_groups = [],
	      mac_group_idx = {},
	      all_ipv4 = [],
	      all_ipv6 = [],
	      all_mac = [];

	uci.foreach(uciconfig, 'lan_node_rule', (cfg) => {
		if (cfg.enabled !== '1')
			return;

		let target_tag, urltest_nodes = [];
		if (cfg.node === 'urltest') {
			urltest_nodes = filter(toArray(cfg.urltest_nodes), isValidNode);
			if (length(urltest_nodes) === 0)
				return;
			target_tag = `cfg-${cfg['.name']}-out`;
		} else {
			if (!isValidNode(cfg.node))
				return;
			if (cfg.node === main_node)
				target_tag = 'main-out';
			else if (dedicated_udp_node && cfg.node === main_udp_node)
				target_tag = 'main-udp-out';
			else
				target_tag = `cfg-${cfg.node}-out`;
		}

		const ipv4_addrs = toArray(cfg.ipv4_addrs),
		      ipv6_addrs = (ipv6_support === '1') ? toArray(cfg.ipv6_addrs) : [],
		      mac_addrs = toArray(cfg.mac_addrs);

		if (length(ipv4_addrs) === 0 && length(ipv6_addrs) === 0 && length(mac_addrs) === 0)
			return;

		push(rules, {
			name: cfg['.name'],
			node: cfg.node,
			target_tag,
			urltest_nodes,
			urltest_interval: cfg.urltest_interval,
			urltest_tolerance: cfg.urltest_tolerance,
			ipv4_addrs,
			ipv6_addrs,
			mac_addrs
		});

		for (let ip in ipv4_addrs)
			push(all_ipv4, ip);
		for (let ip in ipv6_addrs)
			push(all_ipv6, ip);
		for (let mac in mac_addrs) {
			push(all_mac, mac);

			let gidx = mac_group_idx[target_tag];
			if (gidx == null) {
				gidx = length(mac_groups);
				mac_group_idx[target_tag] = gidx;
				push(mac_groups, {
					target_tag,
					redirect_port: need_redirect ? allocPort() : null,
					redirect_tag: need_redirect ? `redirect-lan-${gidx}-in` : null,
					tproxy_port: need_tproxy ? allocPort() : null,
					tproxy_tag: need_tproxy ? `tproxy-lan-${gidx}-in` : null,
					mac_addrs: []
				});
			}
			if (!(mac in mac_groups[gidx].mac_addrs))
				push(mac_groups[gidx].mac_addrs, mac);
		}
	});

	return {
		rules,
		mac_groups,
		all_ipv4: uniq(all_ipv4),
		all_ipv6: uniq(all_ipv6),
		all_mac: uniq(all_mac)
	};
};
/* LAN node rules helper end */
