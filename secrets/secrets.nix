# Centralized key management for agenix
#
# Use SSH public keys directly (agenix/age supports them natively)
# Get host key with: cat /etc/ssh/ssh_host_ed25519_key.pub
#
# To re-encrypt all secrets after modifying this file:
#   cd secrets && agenix --rekey -i /path/to/valid/identity

let
  inherit (import ../lib/ssh-mesh.nix) hosts;
  nexus = hosts.Nexus.hostKey;
  # Disk keys only: age cannot mix post-quantum and ssh-ed25519 recipients in one file.
  nexusPq = "age1pq14dc4uwmuxgsyt3gcgzg4tgm53dvykpph2aucj5pm6qk8z4vw2xncl6f9jv4xwwdgrr9dc360gaf4v5nnw03h399k25nzut9xvfeqwksphvwjdv7tfsquyc6rz8jsnvux4lky306wz9tuhjsmxs4mq8th2hxmgw85yt8llccg5ym2sfcu5cxzg4u5vhqh6eu5jssnc8ypfzgdzjfnselz7jghahj5austp9y3ycwtmgzrmryafycfhxmrh3rmvg7pfxeudxcnjpeurv8ugzpevfckg2zytuscx64ght0myjpnyam292zp3ct82esjhj42gapwzm8jmwp36dnpr3exgrpsnt4h2xwn7cp89utmjnugkugvrhm5c6qchdss8z5q7gdkg0w5ph57522cw3adka5a8wa6u7x9sg02vvrttzgtpf54rzvzkw9enwdejvmfzws5w0x8rlehca3q3zsxf9tz77hm98zl02432kvg0zhgxfp569p0ra7ggaf6em6xwkmpwdunz4alupcrj34fecemh6t4wz446c7vx3tr32yt6dse3c9hz6lrpxh7hpxtze3j6eghv6uvx6rpwfmxuc2n4qprx69e9veesk7wtp3cguxdnnshxd2hysf2vdu5279qhy9l57nphev3wcd7yftrwcrx32wqc5zczl7406fngn2lvpgp2um7tk6524jt34a94tyt4su3jw5hyh65ppj5zg9wfnx6668uxcpy9vd8pmk68uxw3f0dq244m44t5xeqxr7jkdy6krs3px9nx2z4padccgjxrfe2hne2zdz2zx3k5g3t2r9mj0k9pzrapjxm46qt5lecvtejr9z8zaqy2094d3ynqheng6cvqy6mzgqg3wl2dy9y6pvckmps07wskgdhsyglmtpequs9j2jmzmcetsn92f542yrvy47tv9grz4qage3k9fs6f9umv5dcf3t9xnn849haqw8dctqk9jy5hqxu4ver4v8zgzkge6vhlg228sf2np3vfgdp8vdxfzrhtl5usmqkpw4tsjkz7c36ncp0y92y974f5ere2crgcec9ax458a3yst559yfv50ceu4szz56qd4trvyw2h2v50yke23x9rajf7qkt3rtevedgegvfqy67p5m0xe5m7kqtvle6jzppscseay50u0dmxtl48sndkfxmrjm3leuhjkqf8d8r83kpycc2xqlwgjgjyhs5xxcuq78fpzmdyk568ydyy7xghdm3jtt94j50r9d8sc2zukupf8eeqylevtpncm8l0jpqf3etj8d9qad8dqtxq6dfk6axmqvs8rcrp7py50ttszkntkz4t6qr4eaystdxg590k4qljwz7492qz2kv4ncptw4zs9kl64cq34exh66hch9ehtq07e30swelm9wfmxjss3mcnjzdqlq7uas927r4yceenkr69pk42whss679kmm8vw3tfh6x32zzs4zv4mqfravk0fntqstdnqq6z4arfystkufyg48q2h2asng7w5qxuq43mpv8hf25qhg4hssnsly9f445j23yswr3zgc3yqfucsk9qmz8f8ruz40vhjf9cwc4ywrgvcsq2vkgzyuxrsl08wg3adaqr6esdp2jeazc8cxscfzhhg30w2qpkfqxyemux35027ffqx6sgszt7e94jucfs55gvs74szks2s28d76ulftv0tqg5hra8dea2ay39htfm7ynga2gzm3wrxvaesesy4pk6k6jk6vuxxlucc35z24s25tsx8k5dzc0407cgau0afnqxm2zg29nxdn5q04hdpxzgu57napfgkg59jftk0jqdz233myt77hkshhucz68gcgvve3eydt5xxgvqlg4g7zxfvf2ahssfsa9m4y76jd3hllt24k84v090stgpfhxdak6syw08gxsk4agy4g0zy0vmv5c";
  worklaptop = hosts.WorkLaptop.hostKey;
  brightfalls = hosts.BrightFalls.hostKey;
  nightsprings = hosts.NightSprings.hostKey;
  nightspringsNixos = hosts."NightSprings-NixOS".hostKey;
  cauldronlake = hosts.CauldronLake.hostKey;
in
{
  "nexus/disk0.age".publicKeys = [ nexusPq ];
  "nexus/disk1.age".publicKeys = [ nexusPq ];
  "nexus/disk2.age".publicKeys = [ nexusPq ];
  "nexus/disk3.age".publicKeys = [ nexusPq ];
  "nexus/disk4.age".publicKeys = [ nexusPq ];
  "nexus/disk5.age".publicKeys = [ nexusPq ];
  "nexus/disk6.age".publicKeys = [ nexusPq ];
  "nexus/disk7.age".publicKeys = [ nexusPq ];
  "nexus/disk8.age".publicKeys = [ nexusPq ];
  "nexus/disk9.age".publicKeys = [ nexusPq ];

  "nexus/attic-env.age".publicKeys = [ nexus ];
  "nexus/attic-netrc.age".publicKeys = [ nexus ];
  # Telegram bot; also used by the comin deploy hook on BrightFalls/NightSprings/CauldronLake.
  "nexus/janitor.env.age".publicKeys = [
    nexus
    brightfalls
    nightsprings
    nightspringsNixos
    cauldronlake
  ];
  "nexus/restic-env.age".publicKeys = [ nexus ];
  "nexus/restic-password.age".publicKeys = [ nexus ];
  "nexus/route53-env.age".publicKeys = [ nexus ];
  "nexus/fpnas-sync-key.age".publicKeys = [ nexus ];
  "nexus/grafana-admin-password.age".publicKeys = [ nexus ];
  "nexus/grafana-secret-key.age".publicKeys = [ nexus ];
  "nexus/zigbee2mqtt.env.age".publicKeys = [ nexus ];
  "nexus/fuel-finder.age".publicKeys = [ nexus ];
  "nexus/fuel-finder-station.age".publicKeys = [ nexus ];
  "nexus/ssh-mesh-ca.age".publicKeys = [ nexus ];

  "worklaptop/attic-netrc.age".publicKeys = [ worklaptop ];

  "brightfalls/attic-netrc.age".publicKeys = [ brightfalls ];
  # MQTT broker and Zigbee2MQTT device names for the office panel's desk-mqtt.
  "brightfalls/office-mqtt.age".publicKeys = [ brightfalls ];

  "nightsprings/attic-netrc.age".publicKeys = [ nightsprings ];
  "nightsprings-nixos/attic-netrc.age".publicKeys = [ nightspringsNixos ];

  "shared/openrouter.env.age".publicKeys = [
    brightfalls
    nexus
    nightsprings
    nightspringsNixos
    worklaptop
  ];
  # CalDAV base URL, user and app password for the read-only calendar sync
  # (BrightFalls and NightSprings desktops).
  "shared/caldav-url.age".publicKeys = [
    brightfalls
    nightspringsNixos
  ];
  "shared/caldav-user.age".publicKeys = [
    brightfalls
    nightspringsNixos
  ];
  "shared/caldav-password.age".publicKeys = [
    brightfalls
    nightspringsNixos
  ];
  # Location, warnings region and broker for the weather panel's desk-weather
  # (BrightFalls and NightSprings).
  "shared/weather.age".publicKeys = [
    brightfalls
    nightspringsNixos
  ];
}
