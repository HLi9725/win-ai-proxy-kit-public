<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<ProxifierProfile version="102" platform="Windows" product_id="0" product_minver="400">
  <Options>
    <Resolve>
      <AutoModeDetection enabled="false" />
      <ViaProxy enabled="true" />
      <BlockNonATypes enabled="false" />
      <ExclusionList OnlyFromListMode="false">%ComputerName%; localhost; *.local; {{BYPASS_HOSTS}}</ExclusionList>
      <DnsUdpMode>0</DnsUdpMode>
    </Resolve>
    <Encryption mode="basic" />
    <ConnectionLoopDetection enabled="true" resolve="true" />
    <ProcessServices enabled="false" />
    <ProcessOtherUsers enabled="false" />
    <BlockUDP443 enabled="false" />
  </Options>
  <ProxyList>
    <Proxy id="100" type="SOCKS5">
      <Options>48</Options>
      <Port>{{PROXY_PORT}}</Port>
      <Address>{{PROXY_HOST}}</Address>
      <Label>FlClash Local</Label>
    </Proxy>
  </ProxyList>
  <ChainList />
  <RuleList>
    <Rule enabled="true">
      <Action type="Direct" />
      <Applications>FlClash.exe; FlClashCore.exe; FlClashHelperService.exe; mihomo.exe</Applications>
      <Name>FlClash Anti-Loop</Name>
    </Rule>
    <Rule enabled="true">
      <Action type="Direct" />
      <Targets>{{BYPASS_HOSTS}}; 10.0.0.0-10.255.255.255; 172.16.0.0-172.31.255.255; 192.168.0.0-192.168.255.255</Targets>
      <Name>Local and Intranet</Name>
    </Rule>
    <Rule enabled="true">
      <Action type="Proxy">100</Action>
      <Applications>Grok Bot.exe; GrokBot.exe; Cursor.exe; cursor-agent.exe; node.exe; Antigravity.exe; Antigravity IDE.exe; language_server.exe; agy-node.exe; agy.exe; Claude.exe; claude.exe; claude-desktop.exe; claude-ssh-proxy.exe; ChatGPT.exe; codex.exe; Muse.Root.exe; Muse.ChromeHost.exe; Muse.FileWorker.exe</Applications>
      <Name>AI Apps via FlClash</Name>
    </Rule>
    <Rule enabled="true">
      <Action type="Direct" />
      <Name>Default</Name>
    </Rule>
  </RuleList>
</ProxifierProfile>
