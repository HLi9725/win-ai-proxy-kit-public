function FindProxyForURL(url, host) {
  var domains = {{AI_DOMAINS}};
  host = host.toLowerCase().replace(/\.$/, "");
  for (var i = 0; i < domains.length; i++) {
    var suffix = "." + domains[i];
    if (host === domains[i] || host.slice(-suffix.length) === suffix)
      return "PROXY {{ENDPOINT}}";
  }
  return "DIRECT";
}
