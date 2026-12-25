// 由 win-ai-proxy-kit 自动生成，请勿在此文件外手动硬编码密码。
const main = (config) => {
  const groupNames = new Set(
    (config["proxy-groups"] || []).map((group) => group.name),
  );
  const airportCandidates = {{AIRPORT_GROUPS_JSON}};
  const proxy = airportCandidates.find((name) => groupNames.has(name));

  if (!proxy) throw new Error("未匹配订阅代理组，请检查 airportGroupCandidates");

  const hasResidential = {{HAS_RESIDENTIAL_BOOL}};
  const residentialGroup = hasResidential ? "美国住宅出口" : "AI专属出口";
  const fallback = {{FALLBACK_JSON}};
  const original = config.rules || [];
  // Preserve subscription order. Only explicit subscription mode keeps its catch-all.
  const catchAll = /^\s*(MATCH|FINAL)\s*,/i;
  const inherited = fallback === "direct"
    ? []
    : (fallback === "subscription"
        ? original
        : original.filter(rule => !catchAll.test(rule)));
  const lastRule = fallback === "direct"
    ? "MATCH,DIRECT"
    : (fallback === "reject" ? "MATCH,REJECT" : `MATCH,${residentialGroup}`);

  const residentialNodeNames = {{PROXY_NAMES_ARRAY}};
  const removeNames = new Set(["美国原生住宅IP", ...residentialNodeNames]);
  let selectProxies = [];

  if (hasResidential) {
    // 1. 添加美国原生静态住宅 IP 节点（均通过当前订阅的 proxy 组作为第一跳中转）
    config.proxies = (config.proxies || []).filter(
      (item) => !removeNames.has(item.name),
    );
    config.proxies.push(
{{PROXIES_BLOCK}}
    );
    selectProxies = [...residentialNodeNames, proxy];
  } else {
    // 无静态 IP 模式：不注入 SOCKS5 节点，将当前订阅的基础组、其他策略组和全部节点列入「AI专属出口」供自由选择
    const otherGroups = (config["proxy-groups"] || [])
      .map((g) => g && g.name)
      .filter((name) => name && name !== proxy && name !== "美国住宅出口" && name !== "AI专属出口");
    const subNodes = (config.proxies || [])
      .map((item) => item && item.name)
      .filter((name) => name && name !== proxy);
    selectProxies = [proxy, ...Array.from(new Set([...otherGroups, ...subNodes]))];
  }

  // 2. 添加可一键切换的 AI 出口策略组
  config["proxy-groups"] = (config["proxy-groups"] || []).filter(
    (group) =>
      group.name !== "美国住宅出口" && group.name !== "AI专属出口",
  );
  config["proxy-groups"].unshift({
    name: residentialGroup,
    type: "select",
    proxies: selectProxies,
  });

  config["find-process-mode"] = "strict";
  config.profile = { ...(config.profile || {}), "store-selected": true };

  config.rules = [
    "DOMAIN,localhost,DIRECT",
    "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR6,::1/128,DIRECT,no-resolve",

    // Codex / ChatGPT / OpenAI
    `PROCESS-NAME,ChatGPT.exe,${residentialGroup}`,
    `PROCESS-NAME,codex.exe,${residentialGroup}`,
    `PROCESS-NAME,codex-code-mode-host.exe,${residentialGroup}`,
    `DOMAIN-SUFFIX,chatgpt.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,openai.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,oaistatic.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,oaiusercontent.com,${residentialGroup}`,

    // Antigravity / Gemini / Google Cloud SDK
    `PROCESS-NAME,Antigravity.exe,${residentialGroup}`,
    `PROCESS-NAME,Antigravity IDE.exe,${residentialGroup}`,
    `PROCESS-NAME,language_server.exe,${residentialGroup}`,
    `PROCESS-NAME,agy-node.exe,${residentialGroup}`,
    `PROCESS-NAME,agy.exe,${residentialGroup}`,
    `DOMAIN-SUFFIX,google.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,googleapis.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,gstatic.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,googleusercontent.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,antigravity-unleash.goog,${residentialGroup}`,
    `DOMAIN-SUFFIX,run.app,${residentialGroup}`,
    `DOMAIN-SUFFIX,gcr.io,${residentialGroup}`,
    `DOMAIN-SUFFIX,pkg.dev,${residentialGroup}`,
    `DOMAIN-SUFFIX,gemini.google.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,aistudio.google.com,${residentialGroup}`,

    // Firefox 专用浏览器（金融 + AI 全走指定出口，不漏子域名）
    `PROCESS-NAME,firefox.exe,${residentialGroup}`,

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
    `PROCESS-NAME,Cursor.exe,${residentialGroup}`,
    `PROCESS-NAME,cursor-agent.exe,${residentialGroup}`,
    `PROCESS-NAME,node.exe,${residentialGroup}`,
    `DOMAIN-SUFFIX,cursor.sh,${residentialGroup}`,
    `DOMAIN-SUFFIX,cursor.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,cursorapi.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,cursor-cdn.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,cursorvm.com,${residentialGroup}`,

    // Claude
    `PROCESS-NAME,Claude.exe,${residentialGroup}`,
    `PROCESS-NAME,claude.exe,${residentialGroup}`,
    `PROCESS-NAME,claude-desktop.exe,${residentialGroup}`,
    `PROCESS-NAME,claude-ssh-proxy.exe,${residentialGroup}`,
    `DOMAIN-SUFFIX,claude.ai,${residentialGroup}`,
    `DOMAIN-SUFFIX,claude.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,claudeusercontent.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,anthropic.com,${residentialGroup}`,

    // Grok / Grok Bot / xAI 登录与 API
    `PROCESS-NAME,Grok Bot.exe,${residentialGroup}`,
    `PROCESS-NAME,GrokBot.exe,${residentialGroup}`,
    `DOMAIN-SUFFIX,grok.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,x.ai,${residentialGroup}`,

    // Meta / Muse from Meta 登录与 API
    `PROCESS-NAME,Muse.Root.exe,${residentialGroup}`,
    `PROCESS-NAME,Muse.ChromeHost.exe,${residentialGroup}`,
    `PROCESS-NAME,Muse.FileWorker.exe,${residentialGroup}`,
    `DOMAIN-SUFFIX,meta.ai,${residentialGroup}`,
    `DOMAIN-SUFFIX,meta.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,facebook.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,fb.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,fbcdn.net,${residentialGroup}`,
    `DOMAIN-SUFFIX,fbsbx.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,instagram.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,cdninstagram.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,whatsapp.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,whatsapp.net,${residentialGroup}`,

    // 公网 IP 检测（方便验证当前 AI 出口 IP）
    `DOMAIN,ipwho.is,${residentialGroup}`,
    `DOMAIN,api.myip.com,${residentialGroup}`,
    `DOMAIN-SUFFIX,ipapi.co,${residentialGroup}`,
    `DOMAIN,ident.me,${residentialGroup}`,
    `DOMAIN,ip-api.com,${residentialGroup}`,
    `DOMAIN,api.ip.sb,${residentialGroup}`,
    `DOMAIN-SUFFIX,ipinfo.io,${residentialGroup}`,
    `DOMAIN-SUFFIX,ipify.org,${residentialGroup}`,

    ...inherited,
    ...(inherited.some(rule => catchAll.test(rule)) ? [] : [lastRule]),
  ];

  return config;
};
