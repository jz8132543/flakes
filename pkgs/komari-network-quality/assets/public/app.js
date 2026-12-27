"use strict";

const api = "/komari-network-quality/v1/public";
const directions = ["mainland_to_node", "node_to_mainland"];
const hours = { "1h": 1, "6h": 6, "24h": 24, "7d": 168, "30d": 720 };
const labels = new Map(
  Object.entries({
    telecom: "电信",
    unicom: "联通",
    mobile: "移动",
    test: "测试探针",
    measured: "已测量",
    stale: "已过期",
    missing: "暂无数据",
    inconclusive: "无法判定",
    estimated: "估算",
    non_public_path: "公网路径校验失败",
    unavailable: "探针不可用",
    unsupported: "不支持",
    failed: "失败",
    error: "错误",
    online: "在线",
    offline: "离线",
    public: "公网已验证",
    consistent: "一致",
    split: "存在差异",
    fragmented: "发生分片",
    unreachable: "不可达",
    small_tcp: "小包",
    large_tcp: "大包",
    high: "高",
    medium: "中",
    low: "低",
    unknown: "未知",
  }),
);
const state = {
  node: "",
  nodeName: "",
  target: "",
  range: "24h",
  family: "4",
  targets: [],
  features: {},
  metric: null,
  history: null,
};
const $ = (id) => document.getElementById(id);
const list = (value) => (Array.isArray(value) ? value : []);
const number = Number.isFinite;
const value = (v) =>
  number(v) || (typeof v === "string" && v.trim()) ? String(v) : "—";
const label = (v) => labels.get(v) || value(v);
const flag = (v) => (v === true ? "是" : v === false ? "否" : value(v));
const ms = (v) =>
  number(v)
    ? `${v.toLocaleString("zh-CN", { maximumFractionDigits: 3 })} ms`
    : "—";
const micros = (v) => (number(v) ? ms(v / 1000) : "—");
const bytes = (v) => (number(v) ? `${v.toLocaleString("zh-CN")} B` : "—");
const percent = (v) => (number(v) ? `${+v.toFixed(2)}%` : "—");
const asn = (v) => (/^\d+$/.test(value(v)) ? `AS${v}` : value(v));
const dateOptions = {
  timeZone: "Asia/Shanghai",
  hourCycle: "h23",
  hour: "2-digit",
  minute: "2-digit",
};
const stamp = new Intl.DateTimeFormat("zh-CN", {
  ...dateOptions,
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
  second: "2-digit",
});
const validTime = (t) => number(t) && t > 0 && t <= 8640000000000000;
const time = (t) => (validTime(t) ? stamp.format(t) : "—");
const targetName = (t) => `${t.city || t.id} · ${label(t.carrier)}`;
const current = () => state.targets.find((t) => t.id === state.target);

function element(tag, className, content) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (content != null) node.textContent = content;
  return node;
}

function badge(status, title = label(status)) {
  const span = element("span", "badge", title);
  span.dataset.state = status || "missing";
  return span;
}

function facts(entries) {
  const dl = element("dl", "facts");
  for (const [name, content] of entries) {
    const item = element("div");
    item.append(element("dt", "muted", name), element("dd", "", content));
    dl.append(item);
  }
  return dl;
}

function table(title, headings, rows) {
  const scroll = element("div", "table-scroll");
  scroll.tabIndex = 0;
  scroll.setAttribute("role", "region");
  scroll.setAttribute("aria-label", title);
  const grid = element("table");
  const head = grid.createTHead().insertRow();
  for (const name of headings) head.append(element("th", "", name));
  const body = grid.createTBody();
  for (const cells of rows) {
    const tr = body.insertRow();
    for (const cell of cells) tr.append(element("td", "", cell));
  }
  scroll.append(grid);
  return scroll;
}

function directionLabel(direction, target = current(), reverse = false) {
  if (!directions.includes(direction)) return "方向未知";
  const city = target.city || target.id;
  const node = state.nodeName || "未选择节点";
  return (direction === directions[0]) !== reverse
    ? `${city} → ${node}`
    : `${node} → ${city}`;
}

function probes(row) {
  return `源探针 ${value(row.source_probe)} → 目标探针 ${value(row.destination_probe)}`;
}

function pathInfo(path) {
  if (!path) return element("p", "hint", "未提供路径信息");
  return element(
    "p",
    "hint",
    `${value(path.source_public_ip)} → ${value(path.destination_public_ip)} · ` +
      `IPv${value(path.address_family)} · 接口 ${value(path.source_interface)} · 路由表 ${value(path.route_table)} · ${label(path.path_validation)}`,
  );
}

function hasStats(row) {
  const s = row?.stats;
  return (
    s &&
    s.sent !== 0 &&
    (s.sent > 0 ||
      [
        s.p50_ms,
        s.p95_ms,
        s.jitter_ms,
        s.connection_failure_percent,
        s.loss_percent,
      ].some(number))
  );
}

function freshness(row) {
  if (row?.state === "measured" && !hasStats(row)) return "inconclusive";
  return row?.state || "missing";
}

function rowStatus(row) {
  const status = freshness(row);
  const failure =
    row?.status && row.status !== "measured" && row.status !== status;
  return failure ? `${label(status)} · ${label(row.status)}` : label(status);
}

function chooseTarget(targets) {
  const withData = targets.filter((t) =>
    directions.some((d) => hasStats(t.directions?.[d])),
  );
  const mainlandWithData = withData.filter((t) => t.carrier !== "test");
  return (
    current() ||
    mainlandWithData.find((t) =>
      directions.some((d) => {
        const row = t.directions?.[d];
        return hasStats(row) && row.state === "measured";
      }),
    ) ||
    mainlandWithData[0] ||
    withData.find((t) =>
      directions.some((d) => t.directions?.[d]?.state === "measured"),
    ) ||
    withData[0] ||
    targets.find((t) => t.enabled) ||
    targets[0]
  );
}

function renderGroup(root, title, targets) {
  const group = element("optgroup");
  group.label = title;
  for (const t of targets) {
    group.append(
      new Option(`${targetName(t)}${t.enabled ? "" : "（未启用）"}`, t.id),
    );
    const button = element("button", "line");
    button.type = "button";
    button.dataset.target = t.id;
    button.addEventListener("click", () => selectTarget(t.id));
    const header = element("span", "heading");
    const health = element("span", "muted", t.enabled ? "已启用" : "未启用");
    header.append(element("strong", "", targetName(t)), health);
    button.append(header);
    if (t.enabled) {
      for (const d of directions) {
        const row = t.directions?.[d];
        const line = element("span", "snapshot");
        line.append(
          element("span", "", directionLabel(d, t)),
          badge(freshness(row), rowStatus(row)),
        );
        button.append(line);
        if (hasStats(row)) {
          const s = row.stats;
          button.append(
            element(
              "span",
              "muted",
              `P50 ${ms(s.p50_ms)} · P95 ${ms(s.p95_ms)} · 抖动 ${ms(s.jitter_ms)}`,
            ),
            element(
              "span",
              "muted",
              `发送 ${value(s.sent)} / 超时 ${value(s.timeouts)} · TCP 建连失败 ${percent(s.connection_failure_percent)} · 丢包 ${percent(s.loss_percent)}`,
            ),
          );
        }
        if (validTime(row?.measured_at))
          button.append(element("span", "muted", time(row.measured_at)));
      }
    }
    root.append(button);
  }
  if (targets.length) $("target").append(group);
  else root.append(element("p", "hint", "暂无登记线路"));
}

function renderOverview() {
  const mainland = state.targets.filter((t) => t.carrier !== "test");
  const tests = state.targets.filter((t) => t.carrier === "test");
  const enabled = mainland.filter((t) => t.enabled);
  const active = enabled.filter((t) =>
    directions.some((d) => hasStats(t.directions?.[d])),
  );
  $("coverage").textContent = `${active.length} / ${mainland.length} 条有数据`;
  const statuses = enabled.flatMap((t) =>
    directions.map((d) => freshness(t.directions?.[d])),
  );
  const counts = [
    "measured",
    "stale",
    "missing",
    "inconclusive",
    "estimated",
  ].map((status) =>
    badge(
      status,
      `${label(status)} ${statuses.filter((s) => s === status).length}`,
    ),
  );
  $("counts").replaceChildren(
    element("p", "hint", `已启用 ${enabled.length} 条 · 按发起方向统计`),
    ...counts,
  );
  $("test-section").hidden = !tests.length;
  $("test-count").textContent = `${tests.length} 条`;
  $("matrix").replaceChildren();
  $("test-matrix").replaceChildren();
  $("target").replaceChildren();
  renderGroup($("matrix"), "大陆三网", mainland);
  if (tests.length) renderGroup($("test-matrix"), "测试线路", tests);
  $("target").disabled = !state.targets.length;
}

function renderDirections(target) {
  $("selected-title").textContent = targetName(target);
  $("selected-state").textContent =
    `${target.enabled ? "最新快照" : "未启用"} · IPv${state.family}`;
  $("directions").replaceChildren();
  for (const d of directions) {
    const row = target.directions?.[d] || {};
    const card = element("article", "reading");
    const header = element("div", "heading");
    header.append(
      element("strong", "direction", directionLabel(d)),
      badge(freshness(row), rowStatus(row)),
    );
    card.append(
      header,
      element(
        "p",
        "hint",
        `${value(row.protocol).toUpperCase()} · ${time(row.measured_at)}`,
      ),
    );
    const s = row.stats;
    if (hasStats(row)) {
      const primary = element("div", "primary");
      primary.append(
        element("strong", "", ms(s.p50_ms)),
        element("span", "muted", "P50 RTT"),
      );
      const failure = element(
        "p",
        "rates",
        `TCP 建连失败率 ${percent(s.connection_failure_percent)} · 丢包率 ${percent(s.loss_percent)}`,
      );
      if (s.connection_failure_percent > 0 || s.loss_percent > 0)
        failure.classList.add("warning");
      card.append(
        primary,
        failure,
        facts([
          ["P95 RTT", ms(s.p95_ms)],
          ["抖动", ms(s.jitter_ms)],
          ["平均 RTT", ms(s.mean_ms)],
          ["发送", value(s.sent)],
          ["收到", value(s.received)],
          ["超时", value(s.timeouts)],
          ["连接错误", value(s.connection_errors)],
          ["协议错误", value(s.protocol_errors)],
          ["无效响应", value(s.invalid_responses)],
        ]),
      );
    } else
      card.append(
        element("p", "empty", target.enabled ? "暂无有效统计" : "此线路未启用"),
      );
    card.append(element("p", "hint", probes(row)));
    $("directions").append(card);
  }
}

function svg(tag, attributes, content) {
  const node = document.createElementNS("http://www.w3.org/2000/svg", tag);
  for (const [name, v] of Object.entries(attributes))
    node.setAttribute(name, v);
  if (content != null) node.textContent = content;
  return node;
}

const metrics = [...document.querySelectorAll("[data-metric]")];

function drawHistory() {
  if (!state.history) return;
  const { series, resolution, end } = state.history;
  const available = (key) => series.some((p) => number(p.stats?.[key]));
  const key =
    state.metric ||
    [
      "p50_ms",
      "connection_failure_percent",
      "loss_percent",
      "p95_ms",
      "jitter_ms",
    ].find(available) ||
    "p50_ms";
  for (const button of metrics)
    button.setAttribute("aria-pressed", button.dataset.metric === key);
  const name = metrics.find(
    (button) => button.dataset.metric === key,
  ).textContent;
  const chart = $("chart");
  chart.replaceChildren();
  chart.setAttribute("aria-label", `${name} 历史，上海时间`);
  $("chart-legend").replaceChildren();
  if (!available(key)) {
    chart.append(
      svg(
        "text",
        { x: "50%", y: "50%", "text-anchor": "middle" },
        `暂无${name}数据`,
      ),
    );
    return;
  }

  // The API timestamps aggregates at the start of each bucket. Raw jobs run about five minutes apart.
  const start = Math.min(
    series[0].measured_at,
    end - hours[state.range] * 3600000,
  );
  const gap = (resolution || 300) * 1500;
  const width = Math.max(240, chart.clientWidth);
  const left = 58,
    right = width - 10,
    top = 18,
    bottom = 178;
  const rate = key.endsWith("_percent");
  const max = series.reduce(
    (v, p) => (number(p.stats?.[key]) ? Math.max(v, p.stats[key]) : v),
    0,
  );
  const ceiling = rate ? 100 : Math.max(1, Math.ceil(max / 4) * 4);
  const x = (t) => left + ((t - start) / (end - start)) * (right - left);
  const y = (v) => bottom - (v / ceiling) * (bottom - top);
  chart.setAttribute("viewBox", `0 0 ${width} 215`);
  for (let i = 0; i <= 4; i++) {
    const v = (ceiling * i) / 4;
    chart.append(
      svg("line", { x1: left, x2: right, y1: y(v), y2: y(v) }),
      svg(
        "text",
        { x: left - 9, y: y(v) + 4, "text-anchor": "end" },
        rate ? percent(v) : ms(v),
      ),
    );
  }
  const tick = new Intl.DateTimeFormat(
    "zh-CN",
    hours[state.range] < 24
      ? dateOptions
      : { ...dateOptions, month: "2-digit", day: "2-digit" },
  );
  const steps = Math.max(1, Math.min(6, Math.floor((right - left) / 115)));
  for (let i = 0; i <= steps; i++) {
    const t = start + ((end - start) * i) / steps;
    const align = i === 0 ? "start" : i === steps ? "end" : "middle";
    chart.append(
      svg("text", { x: x(t), y: 205, "text-anchor": align }, tick.format(t)),
    );
  }
  for (const d of directions) {
    const group = svg("g", {
      class: d === directions[0] ? "ingress" : "egress",
    });
    const path = svg("path", { class: "chart-line" });
    group.append(path);
    const commands = [];
    let previous = null;
    for (const p of series) {
      if (p.direction !== d) continue;
      const v = p.stats?.[key];
      if (!number(v)) {
        previous = null;
        continue;
      }
      const t = p.measured_at;
      const join = previous != null && t - previous <= gap;
      commands.push(`${join ? "L" : "M"}${x(t)},${y(v)}`);
      const dot = svg("circle", {
        cx: x(t),
        cy: y(v),
        r: d === directions[0] ? 3.6 : 2.3,
      });
      dot.append(
        svg(
          "title",
          {},
          `${directionLabel(d)} · ${time(t)} · ${name} ${rate ? percent(v) : ms(v)}`,
        ),
      );
      group.append(dot);
      previous = t;
    }
    path.setAttribute("d", commands.join(" "));
    chart.append(group);
    $("chart-legend").append(
      element(
        "span",
        "direction",
        `${directionLabel(d)} · ${commands.length ? `${commands.length} 点` : "缺测"}`,
      ),
    );
  }
}

function renderHistory(payload) {
  const resolution = payload.resolution_seconds;
  const series = list(payload.series)
    .filter(
      (p) => validTime(p?.measured_at) && directions.includes(p.direction),
    )
    .sort((a, b) => a.measured_at - b.measured_at);
  $("resolution").textContent =
    resolution === 0
      ? "原始批次"
      : number(resolution)
        ? `按 ${resolution} 秒聚合`
        : "分辨率未知";
  const latest = series.at(-1)?.measured_at;
  const now = Date.now();
  const end =
    latest && (latest > now || now - latest > hours[state.range] * 3600000)
      ? latest
      : now;
  state.history = { series, resolution, end };
  drawHistory();
  $("samples").hidden = !series.length;
  if (series.length)
    $("history-table").replaceChildren(
      table(
        "历史明细",
        [
          "上海时间",
          "发起方向",
          "P50",
          "P95",
          "抖动",
          "TCP 建连失败率",
          "丢包率",
          "发送",
          "超时",
        ],
        [...series]
          .reverse()
          .map(({ measured_at, direction, stats: s }) => [
            time(measured_at),
            directionLabel(direction),
            ms(s?.p50_ms),
            ms(s?.p95_ms),
            ms(s?.jitter_ms),
            percent(s?.connection_failure_percent),
            percent(s?.loss_percent),
            value(s?.sent),
            value(s?.timeouts),
          ]),
      ),
    );
}

function renderRoute(card, row) {
  const route = row.route;
  if (!route) {
    card.append(element("p", "empty", "没有可用的路由快照"));
    return;
  }
  const hops = list(route.hops);
  const endpoint = hops.find((h) => h.address && h.address === route.target);
  const response = (h) =>
    number(h?.response_rate) ? percent(h.response_rate * 100) : "—";
  const arrival =
    route.completed === true
      ? "到达端点"
      : route.completed === false
        ? "未到达端点"
        : "到达状态未知";
  card.append(
    element(
      "p",
      "",
      `${value(route.tool)} · ${arrival} ${value(route.target)} · 端点应答率 ${response(endpoint)}`,
    ),
    pathInfo(route.path),
  );
  const confidence = route.evidence?.confidence ?? row.evidence?.confidence;
  if (confidence != null)
    card.append(element("p", "hint", `路径证据置信度 ${label(confidence)}`));
  const c = route.classification;
  if (c) {
    card.append(
      facts([
        ["推断线路", value(c.label)],
        ["分类置信度", label(c.confidence)],
        ["证据 ASN", list(c.evidence_asns).map(asn).join(" / ") || "—"],
        ["来源", value(c.source)],
        ["分类时间", time(c.measured_at)],
      ]),
    );
  } else card.append(element("p", "hint", "暂无线路分类证据"));
  if (!hops.length) {
    card.append(element("p", "empty", "暂无逐跳数据"));
    return;
  }
  card.append(
    table(
      "逐跳路由",
      [
        "跳数",
        "地址",
        "应答率",
        "超时",
        "RTT 样本",
        "ASN",
        "组织",
        "城市",
        "国家 / 地区",
      ],
      hops.map((h) => [
        value(h.index),
        h === endpoint ? `${h.address}（端点）` : value(h.address),
        response(h),
        value(h.timeouts),
        list(h.rtt_us).map(micros).join(" / ") || "—",
        asn(h.asn),
        value(h.org),
        value(h.city),
        value(h.country),
      ]),
    ),
  );
}

function renderProfiles(card, row) {
  const items = list(row.profiles?.items);
  if (!items.length) {
    card.append(element("p", "empty", "没有可验证的封包样本"));
    return;
  }
  const pair = element("div", "pair");
  for (const item of items) {
    const box = element("div", "reading");
    const header = element("div", "heading");
    const sizesKnown = number(item.wire_bytes) && number(item.target_bytes);
    const mismatch = sizesKnown && item.wire_bytes !== item.target_bytes;
    const verified = item.supported === true && sizesKnown && !mismatch;
    const status = mismatch
      ? "尺寸不符 · 不支持"
      : item.supported === false
        ? "不支持"
        : verified
          ? "已验证"
          : "未验证";
    header.append(
      element("strong", "", `${label(item.name)} · ${value(item.name)}`),
      badge(verified ? "measured" : "unsupported", status),
    );
    box.append(
      header,
      facts([
        ["实测线长", bytes(item.wire_bytes)],
        ["目标线长", bytes(item.target_bytes)],
        ["负载", bytes(item.payload_bytes)],
        ["TCP 头", bytes(item.tcp_header_bytes)],
        ["TCP 选项", bytes(item.tcp_options_bytes)],
        ["MSS", bytes(item.mss)],
        ["禁止分片 DF", flag(item.df)],
        ["路径 MTU", bytes(item.pmtu)],
        ["发生分片", flag(item.fragmented)],
        ["重传次数", value(item.retransmissions)],
        ["拥塞窗口 cwnd", value(item.cwnd)],
        ["RTT", micros(item.rtt_us)],
      ]),
    );
    pair.append(box);
  }
  card.append(pair);
}

function renderBenchmark(card, row, legacy) {
  if (row.path) card.append(pathInfo(row.path));
  if (legacy || row.status !== "measured" || row.timing !== "ack-v1") {
    card.append(
      element(
        "p",
        "warning",
        legacy
          ? "旧版计时没有可验证的收齐确认，速率无效。"
          : "本次测速没有可用的吞吐量。",
      ),
    );
    return;
  }
  card.append(
    facts([
      ["计时方式", row.timing],
      ["任务总耗时", ms(row.duration_ms)],
      ["RTT", ms(row.rtt_ms)],
      ["抖动", ms(row.jitter_ms)],
      ["重传次数", value(row.retransmissions)],
    ]),
  );
  const speed = (v, elapsed) => {
    const mbps = number(v)
      ? v
      : number(row.bytes) && number(elapsed) && elapsed > 0
        ? (row.bytes * 8) / elapsed
        : null;
    return number(mbps) ? `${mbps.toFixed(2)} Mbps` : "—";
  };
  card.append(
    table(
      "应用层吞吐量",
      ["传输", "数据方向", "字节数", "耗时（含控制往返）", "速率"],
      [
        [
          "上传（含确认）",
          directionLabel(row.direction),
          bytes(row.bytes),
          micros(row.upload_us),
          speed(row.upload_mbps, row.upload_us),
        ],
        [
          "下载（含请求）",
          directionLabel(row.direction, current(), true),
          bytes(row.bytes),
          micros(row.download_us),
          speed(row.download_mbps, row.download_us),
        ],
      ],
    ),
  );
}

function renderRecords(id, payload) {
  const root = $(id);
  const rows = list(id === "routes" ? payload.snapshots : payload.runs);
  const unsupported =
    payload.supported === false ||
    (payload.supported == null && state.features[id] === false);
  root.replaceChildren();
  if (unsupported)
    root.append(element("p", "warning", "当前未启用或不支持此项测量。"));
  if (payload.state && !unsupported)
    root.append(badge(payload.state, `最新状态 · ${label(payload.state)}`));
  if (payload.error) root.append(element("p", "warning", value(payload.error)));
  if (!rows.length && !unsupported)
    root.append(element("p", "empty", "所选时段暂无记录"));
  rows.forEach((row, index) => {
    const card = element("details", "record");
    card.open = index === 0;
    const header = element("summary");
    const legacy =
      id === "benchmarks" &&
      (row.reason === "legacy_timing" ||
        row.status === "legacy_timing" ||
        (row.status === "measured" && row.timing !== "ack-v1"));
    header.append(
      element("strong", "", directionLabel(row.direction)),
      legacy
        ? badge("failed", "旧版计时无效 · legacy_timing")
        : badge(row.status),
    );
    if (row.profiles?.verdict)
      header.append(
        element("span", "", `判定：${label(row.profiles.verdict)}`),
      );
    header.append(
      element(
        "span",
        "muted",
        `${time(row.measured_at)} · 运行 ID ${value(row.id)}`,
      ),
    );
    card.append(
      header,
      element(
        "p",
        "hint",
        `${id === "profiles" ? "TCP" : value(row.protocol).toUpperCase()} · ${probes(row)}`,
      ),
    );
    if (id === "routes") renderRoute(card, row);
    if (id === "profiles") renderProfiles(card, row);
    if (id === "benchmarks") renderBenchmark(card, row, legacy);
    root.append(card);
  });
}

function renderBGP(data) {
  const root = $("bgp");
  root.replaceChildren();
  if (data.error)
    root.append(element("p", "warning", `缓存错误：${value(data.error)}`));
  if (data.supported === false) {
    root.append(element("p", "empty", "尚未接入第三方 BGP 缓存"));
    return;
  }
  root.append(
    badge(data.state, `缓存状态 · ${label(data.state)}`),
    facts([
      ["来源", value(data.source)],
      ["采集时间", time(data.collector_timestamp)],
      ["前缀", value(data.prefix)],
      ["对等体数", value(data.peer_count)],
      ["路径数", value(data.path_count)],
    ]),
  );
  const paths = list(data.paths).filter(
    (path) => Array.isArray(path) && path.length,
  );
  if (!paths.length) root.append(element("p", "empty", "暂无可用的 AS 路径"));
  else
    root.append(
      table(
        "第三方 AS 路径",
        ["序号", "AS 路径"],
        paths.map((path, i) => [i + 1, path.map(asn).join(" → ")]),
      ),
    );
}

async function query(action, signal) {
  const url = new URL(`${api}/${action}`, location.origin);
  if (state.node) url.searchParams.set("node", state.node);
  if (action !== "summary") url.searchParams.set("target", state.target);
  url.searchParams.set("range", state.range);
  url.searchParams.set("ip_version", state.family);
  const response = await fetch(url, {
    signal,
    mode: "same-origin",
    redirect: "error",
    cache: "no-store",
    headers: { Accept: "application/json" },
  });
  if (!response.ok)
    throw Object.assign(new Error(`HTTP ${response.status}`), {
      status: response.status,
    });
  const data = await response.json();
  if (!data || typeof data !== "object" || Array.isArray(data))
    throw new Error("响应格式错误");
  return data;
}

function syncLink(push = false) {
  const url = new URL(location.href);
  for (const [key, v] of Object.entries({
    node: state.node,
    target: state.target,
    range: state.range,
    ip_version: state.family,
  })) {
    if (v) url.searchParams.set(key, v);
    else url.searchParams.delete(key);
  }
  if (url.href !== location.href) {
    if (push) history.pushState(null, "", url);
    else history.replaceState(null, "", url);
  }
}

function notice(message) {
  $("notice").textContent = message;
  $("notice").hidden = !message;
}

const panels = {
  latency: "测量历史",
  routes: "路由快照",
  profiles: "封包剖面",
  benchmarks: "测速记录",
  bgp: "BGP 缓存",
};
let request;

function clearDetails(message) {
  state.history = null;
  state.metric = null;
  for (const button of metrics)
    button.setAttribute("aria-pressed", button.dataset.metric === "p50_ms");
  $("selected-title").textContent = "线路详情";
  $("selected-state").replaceChildren();
  $("directions").replaceChildren(element("p", "empty", message));
  $("resolution").replaceChildren();
  $("chart-legend").replaceChildren();
  $("chart").removeAttribute("viewBox");
  $("chart").setAttribute("aria-label", message);
  $("chart").replaceChildren(
    svg("text", { x: "50%", y: "50%", "text-anchor": "middle" }, message),
  );
  $("samples").open = false;
  $("samples").hidden = true;
  $("history-table").replaceChildren();
  for (const id of Object.keys(panels)) {
    if (id !== "latency") $(id).replaceChildren(element("p", "empty", message));
  }
}

async function loadPanel(id, signal) {
  try {
    const payload = await query(id, signal);
    if (signal.aborted) return;
    if (id === "latency") renderHistory(payload);
    else if (id === "bgp") renderBGP(payload);
    else renderRecords(id, payload);
  } catch (error) {
    if (signal.aborted) return;
    const message = `${panels[id]}加载失败，请刷新重试。`;
    if (id === "latency") {
      $("resolution").textContent = "历史不可用";
      $("chart").setAttribute("aria-label", message);
      $("chart").replaceChildren(
        svg("text", { x: "50%", y: "50%", "text-anchor": "middle" }, message),
      );
    } else $(id).replaceChildren(element("p", "warning", message));
  }
}

function selectTarget(id, push = true) {
  request?.abort();
  request = new AbortController();
  state.target = id;
  $("target").value = id;
  for (const button of document.querySelectorAll("[data-target]"))
    button.setAttribute("aria-pressed", button.dataset.target === id);
  syncLink(push);
  if (push) notice("");
  if (!state.node || !current()) {
    clearDetails(state.node ? "暂无登记线路" : "暂无可用节点");
    return;
  }
  clearDetails("加载中…");
  renderDirections(current());
  for (const key of Object.keys(panels)) loadPanel(key, request.signal);
}

async function loadSummary(push = false) {
  request?.abort();
  request = new AbortController();
  const { signal } = request;
  if (push) syncLink(true);
  notice("");
  state.targets = [];
  $("target").disabled = true;
  $("target").replaceChildren(new Option("加载中…", ""));
  $("updated").textContent = "正在刷新…";
  $("range").value = state.range;
  for (const b of document.querySelectorAll("[data-family]"))
    b.setAttribute("aria-pressed", b.dataset.family === state.family);
  for (const id of [
    "coverage",
    "counts",
    "test-count",
    "test-matrix",
    "matrix",
  ])
    $(id).replaceChildren();
  $("test-section").hidden = true;
  clearDetails("加载中…");
  try {
    let data;
    try {
      data = await query("summary", signal);
    } catch (error) {
      if (signal.aborted || !state.node || ![400, 404].includes(error.status))
        throw error;
      state.node = "";
      notice("所选节点不存在或不可用，已请求默认节点。");
      data = await query("summary", signal);
    }
    if (signal.aborted) return;
    if (!Array.isArray(data.nodes) || !Array.isArray(data.targets))
      throw new Error("概览格式错误");
    const node =
      data.nodes.find((n) => n.id === (data.node || state.node)) ||
      data.nodes[0];
    state.node = node?.id || "";
    state.nodeName = node?.name || state.node;
    $("node").replaceChildren(
      ...data.nodes.map((n) => new Option(n.name || n.id, n.id)),
    );
    if (!node) $("node").append(new Option("暂无节点", ""));
    $("node").disabled = !node;
    $("node").value = state.node;
    state.targets = data.targets;
    state.features = data.features || {};
    const target = chooseTarget(state.targets);
    if (state.target && state.target !== target?.id)
      notice("所选线路不存在，已重新选择。");
    renderOverview();
    $("updated").textContent = `概览刷新 ${time(Date.now())}`;
    selectTarget(target?.id || "", false);
  } catch (error) {
    if (signal.aborted) return;
    $("updated").textContent = "刷新失败";
    $("target").replaceChildren(new Option("无法加载", ""));
    notice(
      `网络质量概览加载失败${error.status ? `（HTTP ${error.status}）` : ""}，请刷新重试。`,
    );
    clearDetails("概览不可用");
  }
}

function readLink() {
  const params = new URLSearchParams(location.search);
  state.node = params.get("node") || "";
  state.target = params.get("target") || "";
  state.range = Object.hasOwn(hours, params.get("range"))
    ? params.get("range")
    : "24h";
  state.family = params.get("ip_version") === "6" ? "6" : "4";
  $("node").value = state.node;
  loadSummary();
}

$("refresh").addEventListener("click", () => loadSummary());
$("node").addEventListener("change", (event) => {
  state.node = event.target.value;
  loadSummary(true);
});
$("target").addEventListener("change", (event) =>
  selectTarget(event.target.value),
);
$("range").addEventListener("change", (event) => {
  state.range = event.target.value;
  loadSummary(true);
});
for (const button of document.querySelectorAll("[data-family]"))
  button.addEventListener("click", () => {
    if (state.family === button.dataset.family) return;
    state.family = button.dataset.family;
    loadSummary(true);
  });
for (const button of metrics)
  button.addEventListener("click", () => {
    state.metric = button.dataset.metric;
    for (const item of metrics)
      item.setAttribute("aria-pressed", item === button);
    drawHistory();
  });
if (window.matchMedia("(max-width: 900px)").matches) $("overview").open = false;
if (window.ResizeObserver) new ResizeObserver(drawHistory).observe($("chart"));
window.addEventListener("popstate", readLink);
readLink();
