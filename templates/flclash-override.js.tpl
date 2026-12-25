// 由 win-ai-proxy-kit 自动生成，请勿在此文件外手动硬编码密码。
const main = (config) => {
  const ipMode = {{IP_MODE_JSON}}; // "follow" | "subscription" | "static"
  const airportCandidates = {{AIRPORT_GROUPS_JSON}};
  const fallback = {{FALLBACK_JSON}};
  const aiBrowserProcesses = {{AI_BROWSER_PROCESSES_JSON}};
  const residentialNodeNames = {{PROXY_NAMES_ARRAY}};
  const reservedGroupNames = new Set(["美国住宅出口", "AI专属出口"]);
  const infoNodeRe = /(剩余流量|套餐到期|到期时间|过期时间|距离下次|流量重置|官网|网址|更新订阅|traffic|expire|reset|website)/i;
  const nonProxyNameRe = /(?:(?:^|[\s_\-|])(?:ad|ads|adblock|reject|direct|block|ban|hijacking)(?=$|[\s_\-|])|广告|拦截|去广告|直连|国内|全球直连|苹果服务|微软服务)/i;
  const builtinNonProxy = new Set(["DIRECT", "REJECT", "REJECT-DROP", "PASS"]);
  const staleTargetRe = /,\s*(美国住宅出口|AI专属出口)\s*(?:,\s*no-resolve\s*)?$/i;

  const isOnlyBuiltinNonProxy = (g) => {
    if (!g) return true;
    const hasUse = Array.isArray(g.use) && g.use.length > 0;
    if (!hasUse && Array.isArray(g.proxies) && g.proxies.length > 0) {
      return g.proxies.every(
        (p) =>
          typeof p === "string" &&
          builtinNonProxy.has(p.trim().toUpperCase()),
      );
    }
    return false;
  };
  const isNonProxyGroup = (g) => {
    if (!g) return true;
    if (nonProxyNameRe.test(g.name)) return true;
    return isOnlyBuiltinNonProxy(g);
  };

  const providerNames =
    config["proxy-providers"] && typeof config["proxy-providers"] === "object"
      ? Object.keys(config["proxy-providers"]).filter(Boolean)
      : [];

  const rawGroups = Array.isArray(config["proxy-groups"])
    ? config["proxy-groups"]
    : [];
  const rawProxies = Array.isArray(config.proxies) ? config.proxies : [];

  // 识别此前注入的静态住宅链式节点（切换模式或重复覆写时一并清理）
  const oldResGroup = rawGroups.find((g) => g && g.name === "美国住宅出口");
  const oldResRefs = new Set(
    oldResGroup && Array.isArray(oldResGroup.proxies)
      ? oldResGroup.proxies
      : [],
  );
  const removeNames = new Set(["美国原生住宅IP", ...residentialNodeNames]);
  for (const item of rawProxies) {
    if (
      item &&
      typeof item.name === "string" &&
      oldResRefs.has(item.name) &&
      item["dialer-proxy"]
    ) {
      removeNames.add(item.name);
    }
  }

  // 无论何种模式都先清理残留的旧住宅链式节点，保证幂等与模式切换无残留
  const baseProxies = rawProxies.filter(
    (item) => item && !removeNames.has(item.name),
  );
  if (Array.isArray(config.proxies)) {
    config.proxies = baseProxies;
  }

  const allNodeNames = Array.from(
    new Set(
      baseProxies
        .map((item) =>
          item && typeof item.name === "string" ? item.name.trim() : "",
        )
        .filter(Boolean),
    ),
  );
  const filteredNodes = allNodeNames.filter((name) => !infoNodeRe.test(name));
  const realNodes = filteredNodes.length > 0 ? filteredNodes : allNodeNames;

  // 移除旧的「美国住宅出口 / AI专属出口」，并清理其他策略组中对它们的引用
  const existingGroups = rawGroups
    .filter(
      (g) =>
        g &&
        typeof g.name === "string" &&
        g.name.trim() &&
        !reservedGroupNames.has(g.name),
    )
    .map((g) => {
      if (Array.isArray(g.proxies)) {
        return {
          ...g,
          proxies: g.proxies.filter((n) => !reservedGroupNames.has(n) && !removeNames.has(n)),
        };
      }
      return { ...g };
    });

  const repairEmptyGroup = (g) => {
    if (realNodes.length > 0) {
      g.proxies = realNodes.slice();
    } else if (providerNames.length > 0) {
      delete g.proxies;
      g.use = providerNames.slice();
    } else {
      g.proxies = ["DIRECT"];
    }
  };

  // 先修复因移除旧 AI/住宅策略组而变空的策略组（直接使用真实节点，避免引入新循环）
  for (const g of existingGroups) {
    const hasUse = Array.isArray(g.use) && g.use.length > 0;
    if (Array.isArray(g.proxies) && g.proxies.length === 0 && !hasUse) {
      repairEmptyGroup(g);
    }
  }

  const original = Array.isArray(config.rules) ? config.rules : [];
  // 清理此前覆写遗留的规则（指向旧 AI/住宅策略组）
  const cleanOriginal = original.filter(
    (rule) => typeof rule === "string" && !staleTargetRe.test(rule),
  );

  // 从原订阅最后的 MATCH / FINAL 规则中识别实际主出口策略组
  let matchTarget = "";
  for (let i = cleanOriginal.length - 1; i >= 0; i--) {
    const m = cleanOriginal[i].match(
      /^\s*(?:MATCH|FINAL)\s*,\s*([^,]+?)\s*(?:,.*)?$/i,
    );
    if (m && m[1]) {
      matchTarget = m[1].trim();
      break;
    }
  }

  const groupByName = new Map(existingGroups.map((g) => [g.name, g]));
  const candidateMatch = airportCandidates.find(
    (name) =>
      !reservedGroupNames.has(name) &&
      groupByName.has(name) &&
      !isOnlyBuiltinNonProxy(groupByName.get(name)),
  );
  const matchGroup =
    matchTarget &&
    groupByName.has(matchTarget) &&
    !isNonProxyGroup(groupByName.get(matchTarget))
      ? matchTarget
      : "";
  const firstSelect = existingGroups.find(
    (g) => g.type === "select" && !isNonProxyGroup(g),
  );
  const firstAny = existingGroups.find((g) => !isNonProxyGroup(g));

  let proxy =
    candidateMatch ||
    matchGroup ||
    (firstSelect && firstSelect.name) ||
    (firstAny && firstAny.name) ||
    "";

  if (!proxy) {
    if (realNodes.length > 0 || providerNames.length > 0) {
      const defaultGroup = {
        name: "默认代理",
        type: "select",
      };
      if (realNodes.length > 0) defaultGroup.proxies = realNodes.slice();
      if (providerNames.length > 0) defaultGroup.use = providerNames.slice();
      existingGroups.unshift(defaultGroup);
      groupByName.set("默认代理", defaultGroup);
      proxy = "默认代理";
    } else {
      throw new Error(
        "未检测到可用订阅策略组、节点或 proxy-providers，请先在 FlClash 中导入可用订阅",
      );
    }
  }

  // DFS 检测并修复策略组间的直接与间接循环引用
  const breakCycles = () => {
    const state = new Map(); // 0=unvisited, 1=visiting, 2=visited
    const dfs = (name) => {
      state.set(name, 1);
      const g = groupByName.get(name);
      if (g && Array.isArray(g.proxies)) {
        const nextProxies = [];
        let removed = false;
        for (const target of g.proxies) {
          if (groupByName.has(target)) {
            const st = state.get(target) || 0;
            if (st === 1) {
              removed = true;
              continue;
            }
            if (st === 0) dfs(target);
          }
          nextProxies.push(target);
        }
        if (removed) {
          g.proxies = nextProxies;
          const hasUse = Array.isArray(g.use) && g.use.length > 0;
          if (g.proxies.length === 0 && !hasUse) {
            repairEmptyGroup(g);
          }
        }
      }
      state.set(name, 2);
    };
    for (const g of existingGroups) {
      if ((state.get(g.name) || 0) === 0) dfs(g.name);
    }
  };
  breakCycles();

  const verifyNoCycles = () => {
    const state = new Map();
    const dfs = (name) => {
      state.set(name, 1);
      const g = groupByName.get(name);
      if (g && Array.isArray(g.proxies)) {
        for (const target of g.proxies) {
          if (!groupByName.has(target)) continue;
          const st = state.get(target) || 0;
          if (st === 1) {
            throw new Error(
              `策略组存在无法自动修复的循环引用：${name} -> ${target}`,
            );
          }
          if (st === 0) dfs(target);
        }
      }
      state.set(name, 2);
    };
    for (const g of existingGroups) {
      if ((state.get(g.name) || 0) === 0) dfs(g.name);
    }
  };
  verifyNoCycles();

  // Preserve subscription order. Only explicit subscription mode keeps its catch-all.
  const catchAll = /^\s*(MATCH|FINAL)\s*,/i;
  const inherited =
    fallback === "direct"
      ? []
      : fallback === "subscription"
        ? cleanOriginal
        : cleanOriginal.filter((rule) => !catchAll.test(rule));

  let aiTarget = proxy;
  if (ipMode === "static") {
    // 1. 静态住宅 IP 模式：注入美国原生静态住宅 IP 链式节点（以当前订阅 proxy 组为第一跳中转）
    config.proxies = baseProxies.slice();
    config.proxies.push(
{{PROXIES_BLOCK}}
    );
    aiTarget = "美国住宅出口";
    existingGroups.unshift({
      name: aiTarget,
      type: "select",
      proxies: [...residentialNodeNames, proxy],
    });
  } else if (ipMode === "subscription") {
    // 2. AI 独立选择节点模式（推荐）：不注入 SOCKS5，生成「AI专属出口」供自由选择
    const otherGroups = existingGroups
      .map((g) => g.name)
      .filter((name) => name && name !== proxy);
    const selectProxies = [
      proxy,
      ...Array.from(new Set([...otherGroups, ...realNodes])).filter(
        (name) => name !== proxy,
      ),
    ];
    const aiGroup = {
      name: "AI专属出口",
      type: "select",
      proxies: selectProxies,
    };
    if (providerNames.length > 0) {
      aiGroup.use = providerNames.slice();
    }
    aiTarget = "AI专属出口";
    existingGroups.unshift(aiGroup);
  }
  // 3. follow 模式：不注入 SOCKS5 也不新建额外策略组，AI 流量直接跟随 proxy

  const lastRule =
    fallback === "direct"
      ? "MATCH,DIRECT"
      : fallback === "reject"
        ? "MATCH,REJECT"
        : fallback === "subscription"
          ? `MATCH,${proxy}`
          : `MATCH,${aiTarget}`;

  config["proxy-groups"] = existingGroups;
  config["find-process-mode"] = "strict";
  config.profile = { ...(config.profile || {}), "store-selected": true };

  const generatedRules = [
    "DOMAIN,localhost,DIRECT",
    "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR6,::1/128,DIRECT,no-resolve",
    "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
    "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",

    // 国内 AI 客户端与服务（强制直连，不走海外代理）
    "PROCESS-NAME,WorkBuddy.exe,DIRECT",
    "PROCESS-NAME,CodeBuddy.exe,DIRECT",
    "PROCESS-NAME,Doubao.exe,DIRECT",
    "PROCESS-NAME,Yuanbao.exe,DIRECT",
    "DOMAIN-SUFFIX,workbuddy.cn,DIRECT",
    "DOMAIN-SUFFIX,codebuddy.cn,DIRECT",
    "DOMAIN-SUFFIX,tencentcloudapi.com,DIRECT",
    "DOMAIN-SUFFIX,deepseek.com,DIRECT",
    "DOMAIN-SUFFIX,moonshot.cn,DIRECT",
    "DOMAIN-SUFFIX,doubao.com,DIRECT",
    "DOMAIN-SUFFIX,volces.com,DIRECT",
    "DOMAIN-SUFFIX,aliyuncs.com,DIRECT",
    "DOMAIN-SUFFIX,baidubce.com,DIRECT",
    "DOMAIN-SUFFIX,bigmodel.cn,DIRECT",

    // Codex / ChatGPT / OpenAI
    `PROCESS-NAME,ChatGPT.exe,${aiTarget}`,
    `PROCESS-NAME,codex.exe,${aiTarget}`,
    `PROCESS-NAME,codex-code-mode-host.exe,${aiTarget}`,
    `DOMAIN-SUFFIX,chatgpt.com,${aiTarget}`,
    `DOMAIN-SUFFIX,openai.com,${aiTarget}`,
    `DOMAIN-SUFFIX,oaistatic.com,${aiTarget}`,
    `DOMAIN-SUFFIX,oaiusercontent.com,${aiTarget}`,

    // Antigravity / Gemini / Google Cloud SDK
    `PROCESS-NAME,Antigravity.exe,${aiTarget}`,
    `PROCESS-NAME,Antigravity IDE.exe,${aiTarget}`,
    `PROCESS-NAME,language_server.exe,${aiTarget}`,
    `PROCESS-NAME,agy-node.exe,${aiTarget}`,
    `PROCESS-NAME,agy.exe,${aiTarget}`,
    `DOMAIN-SUFFIX,google.com,${aiTarget}`,
    `DOMAIN-SUFFIX,googleapis.com,${aiTarget}`,
    `DOMAIN-SUFFIX,gstatic.com,${aiTarget}`,
    `DOMAIN-SUFFIX,googleusercontent.com,${aiTarget}`,
    `DOMAIN-SUFFIX,antigravity-unleash.goog,${aiTarget}`,
    `DOMAIN-SUFFIX,run.app,${aiTarget}`,
    `DOMAIN-SUFFIX,gcr.io,${aiTarget}`,
    `DOMAIN-SUFFIX,pkg.dev,${aiTarget}`,
    `DOMAIN-SUFFIX,gemini.google.com,${aiTarget}`,
    `DOMAIN-SUFFIX,aistudio.google.com,${aiTarget}`,

    // 专用浏览器（全流量走指定 AI 出口，不漏子域名；可在配置或菜单 [2] 中自选）
    ...(Array.isArray(aiBrowserProcesses)
      ? aiBrowserProcesses.map((proc) => `PROCESS-NAME,${proc},${aiTarget}`)
      : []),

    // Git / GitHub（大流量，走普通高速节点）
    `PROCESS-NAME,git.exe,${proxy}`,
    `PROCESS-NAME,git-remote-https.exe,${proxy}`,
    `DOMAIN-SUFFIX,github.com,${proxy}`,
    `DOMAIN-SUFFIX,githubusercontent.com,${proxy}`,
    `DOMAIN-SUFFIX,githubassets.com,${proxy}`,
    `DOMAIN-SUFFIX,github.io,${proxy}`,
    `DOMAIN-SUFFIX,githubapp.com,${proxy}`,
    `DOMAIN-SUFFIX,github.dev,${proxy}`,
    `DOMAIN-SUFFIX,githubstatus.com,${proxy}`,
    `DOMAIN-SUFFIX,githubcopilot.com,${proxy}`,

    // Cursor
    `PROCESS-NAME,Cursor.exe,${aiTarget}`,
    `PROCESS-NAME,cursor-agent.exe,${aiTarget}`,
    `PROCESS-NAME,node.exe,${aiTarget}`,
    `DOMAIN-SUFFIX,cursor.sh,${aiTarget}`,
    `DOMAIN-SUFFIX,cursor.com,${aiTarget}`,
    `DOMAIN-SUFFIX,cursorapi.com,${aiTarget}`,
    `DOMAIN-SUFFIX,cursor-cdn.com,${aiTarget}`,
    `DOMAIN-SUFFIX,cursorvm.com,${aiTarget}`,

    // Claude
    `PROCESS-NAME,Claude.exe,${aiTarget}`,
    `PROCESS-NAME,claude.exe,${aiTarget}`,
    `PROCESS-NAME,claude-desktop.exe,${aiTarget}`,
    `PROCESS-NAME,claude-ssh-proxy.exe,${aiTarget}`,
    `DOMAIN-SUFFIX,claude.ai,${aiTarget}`,
    `DOMAIN-SUFFIX,claude.com,${aiTarget}`,
    `DOMAIN-SUFFIX,claudeusercontent.com,${aiTarget}`,
    `DOMAIN-SUFFIX,anthropic.com,${aiTarget}`,

    // Grok / Grok Bot / xAI 登录与 API
    `PROCESS-NAME,Grok Bot.exe,${aiTarget}`,
    `PROCESS-NAME,GrokBot.exe,${aiTarget}`,
    `DOMAIN-SUFFIX,grok.com,${aiTarget}`,
    `DOMAIN-SUFFIX,x.ai,${aiTarget}`,

    // Meta / Muse from Meta 登录与 API
    `PROCESS-NAME,Muse.Root.exe,${aiTarget}`,
    `PROCESS-NAME,Muse.ChromeHost.exe,${aiTarget}`,
    `PROCESS-NAME,Muse.FileWorker.exe,${aiTarget}`,
    `DOMAIN-SUFFIX,meta.ai,${aiTarget}`,
    `DOMAIN-SUFFIX,meta.com,${aiTarget}`,
    `DOMAIN-SUFFIX,facebook.com,${aiTarget}`,
    `DOMAIN-SUFFIX,fb.com,${aiTarget}`,
    `DOMAIN-SUFFIX,fbcdn.net,${aiTarget}`,
    `DOMAIN-SUFFIX,fbsbx.com,${aiTarget}`,
    `DOMAIN-SUFFIX,instagram.com,${aiTarget}`,
    `DOMAIN-SUFFIX,cdninstagram.com,${aiTarget}`,
    `DOMAIN-SUFFIX,whatsapp.com,${aiTarget}`,
    `DOMAIN-SUFFIX,whatsapp.net,${aiTarget}`,

    // 公网 IP 检测（方便验证当前 AI 出口 IP）
    `DOMAIN,ipwho.is,${aiTarget}`,
    `DOMAIN,api.myip.com,${aiTarget}`,
    `DOMAIN-SUFFIX,ipapi.co,${aiTarget}`,
    `DOMAIN,ident.me,${aiTarget}`,
    `DOMAIN,ip-api.com,${aiTarget}`,
    `DOMAIN,api.ip.sb,${aiTarget}`,
    `DOMAIN-SUFFIX,ipinfo.io,${aiTarget}`,
    `DOMAIN-SUFFIX,ipify.org,${aiTarget}`,
    `DOMAIN-SUFFIX,ping0.cc,${aiTarget}`,

    ...inherited,
    ...(inherited.some((rule) => catchAll.test(rule)) ? [] : [lastRule]),
  ];

  // 去重并保持首次出现顺序，确保重复执行幂等
  config.rules = Array.from(new Set(generatedRules));

  return config;
};
