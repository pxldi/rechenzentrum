{ ... }:

let
  # A dnsmasq server rule also covers descendants. Keep the atlas's child names local.
  localDomains = "/pxldi.de/*.rom.pxldi.de/";
in
{
  # A private network for the node and the admin devices, so management access
  # (sshd, the API server, out-of-band consoles) needs no port forward and the
  # node's only inbound path from the internet can be 443 to Traefik.
  services.tailscale = {
    enable = true;
    # Opens UDP 41641 for direct connections. Without it traffic still works but
    # falls back to a DERP relay -- slower, and it routes through Tailscale's
    # infrastructure rather than point to point.
    openFirewall = true;
    # "client" is the right level here: it lets this node use an exit node or
    # accept subnet routes if that is ever wanted, without advertising itself as
    # a router. "server" would enable IP forwarding, which this node does not
    # need and which interacts with flannel in ways not worth inviting.
    useRoutingFeatures = "client";
    # A tailnet request to Traefik's externalIP is DNATed to the pod and then
    # forwarded from tailscale0 to cni0. Tailscale marks every packet forwarded
    # from tailscale0 and masquerades it in ts-postrouting, so Traefik saw
    # 10.42.0.1 and `internal-only` refused every tailnet client. This node
    # advertises no subnet routes, so the masquerade had nothing to do here.
    extraSetFlags = [ "--snat-subnet-routes=false" ];
  };

  # Split DNS for the tailnet. The house-only routes (the `internal-only`
  # middleware) accept the LAN and the tailnet, but a tailnet device away from
  # home asked public DNS for *.pxldi.de, got the house's public address and
  # arrived over the internet with its mobile address, so every one of those
  # routes answered 403 even with Tailscale on. At home AdGuard rewrites the
  # names to the node; nothing did the same for the tailnet, and the router
  # that runs AdGuard is not on it.
  #
  # We route the zone through this node in the Tailscale admin console.
  # Keep internal traffic on the tailnet so Traefik sees the client's tailnet address.
  services.dnsmasq = {
    enable = true;
    # The node keeps its own resolver; this server is for tailnet clients only.
    resolveLocalQueries = false;
    settings = {
      interface = "tailscale0";
      except-interface = "lo";
      # tailscale0 comes up after dnsmasq may have started.
      bind-dynamic = true;
      no-resolv = true;
      no-hosts = true;
      # Only the atlas needs public answers from Unbound in cluster-dns.nix.
      server = [ "/rom.pxldi.de/10.42.0.1" ];
      address = "${localDomains}100.122.211.109";
      # Without this, every other record type (AAAA, HTTPS) for these names
      # got REFUSED, because no-resolv leaves nothing to forward to. Browsers
      # ask for A and AAAA together, and a REFUSED AAAA made the phone report
      # the name as not found now and then. local= answers those with an
      # empty NOERROR instead.
      local = localDomains;
      # dnsmasq hands out TTL 0 by default, so every lookup crossed the
      # tailnet again. A minute is long enough to cache and short enough
      # that a client turning Tailscale off does not hold the address long.
      local-ttl = 60;
    };
  };

  # 6443 is the API server. It used to be open on every interface, the LAN
  # included. A kubeconfig names the node's tailnet address and sets
  # tls-server-name to `rechenzentrum`: the serving certificate carries that
  # name but not the tailnet address.
  networking.firewall.interfaces.tailscale0 = {
    allowedUDPPorts = [ 53 ];
    allowedTCPPorts = [ 53 6443 ];
  };

  # The ports above are not what limits the tailnet. tailscaled puts its own
  # chain, ts-input, in front of the NixOS one, and it accepts everything that
  # arrives on tailscale0. Until 2026-12-28 this file claimed otherwise, and the
  # kubelet (10250), node-exporter (9100), Home Assistant (8123) and the Matter
  # server (5580), which has no login, answered every tailnet device.
  #
  # mangle INPUT runs before filter INPUT, so a drop here cannot be undone by
  # ts-input. Traffic to Traefik and to pods is DNATed and forwarded, so it
  # never passes this chain. Home Assistant stays reachable through Traefik.
  #
  # 48222 is sshd and 6443 the API server. Losing either from this list means
  # recovering through the out-of-band console.
  networking.firewall.extraCommands = ''
    ip46tables -t mangle -N tailnet-in 2>/dev/null || true
    ip46tables -t mangle -F tailnet-in
    ip46tables -t mangle -A tailnet-in -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
    iptables -w -t mangle -A tailnet-in -p icmp -j RETURN
    ip6tables -w -t mangle -A tailnet-in -p ipv6-icmp -j RETURN
    ip46tables -t mangle -A tailnet-in -p tcp -m multiport --dports 53,80,443,6443,48222 -j RETURN
    ip46tables -t mangle -A tailnet-in -p udp -m multiport --dports 53,443 -j RETURN
    ip46tables -t mangle -A tailnet-in -j DROP
    ip46tables -t mangle -D INPUT -i tailscale0 -j tailnet-in 2>/dev/null || true
    ip46tables -t mangle -A INPUT -i tailscale0 -j tailnet-in
  '';
  networking.firewall.extraStopCommands = ''
    ip46tables -t mangle -D INPUT -i tailscale0 -j tailnet-in 2>/dev/null || true
    ip46tables -t mangle -F tailnet-in 2>/dev/null || true
    ip46tables -t mangle -X tailnet-in 2>/dev/null || true
  '';
}
