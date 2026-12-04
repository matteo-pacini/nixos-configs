# SSH mesh: which host may SSH into which, enforced by an OpenSSH user CA.
#
# Pure data, imported by modules/{nixos,darwin}/ssh-mesh.nix,
# modules/home-manager/ssh.nix, hosts/Nexus/services/ssh-ca.nix,
# lib/ssh-mesh-krl.nix, lib/mk-host.nix (ageKey) and secrets/secrets.nix
# (ageKey, or hostKey for a host without one).
# See docs/ssh-mesh-handbook.md.
let
  # Public half of secrets/nexus/ssh-mesh-ca.age, the key the signer signs with.
  # ECDSA P-384, not ML-DSA: Apple's OpenSSH 10.5 (NightSprings' sshd, both
  # Macs' clients) has no ML-DSA. Move to ML-DSA once macOS ships OpenSSH >= 10.6.
  # WAIT-FOR manual: none (checked 2026-12-03)
  caPublicKey = "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBLgXkeVkPwm4BNhNF6UnHH1yWtefYvjqNH640IKbfDGYVM0KfmihcoqY5CEYNuUG3f1BtIDPXX81nieTUo65zjek6wBkUAm/N/ZeYHEpk0BJpdIXt8GF5OkJlYaL+ppggw== ssh-mesh-ca";
in
{
  inherit caPublicKey;

  # CAs whose user certs destinations and the signer accept, and that the KRL
  # covers. A CA rotation lists the retired CA here too until every host has
  # renewed under caPublicKey (docs/ssh-mesh-handbook.md).
  trustedCaKeys = [ caPublicKey ];

  # Key types the signer certifies for mesh client keys (~/.ssh/mesh), each
  # checked for its size. ssh-mesh-renew generates ecdsa-sha2-nistp384 keys and
  # re-keys a host whose cert is for any other type.
  # Add ssh-mldsa44-ed25519 (and a size check for it in ssh-mesh-sign) once
  # macOS ships OpenSSH >= 10.6.
  # WAIT-FOR manual: none (checked 2026-12-03)
  userKeyTypes = [ "ecdsa-sha2-nistp384" ];

  # The host running the signer (sshca user). Clients renew against it.
  signer = "Nexus";

  # principal: cert principal for logins into this host, and the cert key ID
  #   (source identity) when this host is the client.
  # user: account mesh logins land in. lan/tailscale/port: only on hosts that
  #   run sshd. hostKey: /etc/ssh/ssh_host_ed25519_key.pub, the agenix
  #   recipient for this host if it has no ageKey; not pinned in known_hosts.
  #   hostKeys: every host key mesh hosts pin in known_hosts for lan/tailscale
  #   on port; only on hosts that run sshd. initrd: an initrd sshd (LUKS
  #   unlock) on its own port, pinned for lan only, with its own hostKeys.
  #   ageKey: post-quantum age recipient of /etc/agenix/host-pq.key; a host
  #   with one decrypts with that key first. lanOnly: this host has no
  #   Tailscale, so its outbound mesh connections use lan; every other source
  #   uses tailscale. A destination without tailscale is reached over lan only.
  hosts = {
    Nexus = {
      principal = "nexus";
      user = "matteo";
      lan = "nexus.home.internal";
      tailscale = "nexus-ts.walrus-draconis.ts.net";
      port = 1788;
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICqoR66tb+LELPbehy1TJp0Y8hHVYPEgtg1WUDMILe/n";
      hostKeys = [
        "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBJNTxRn07LrbQiU2uvyoObZzZviYg0KkLmI68ZJp/d6Wjj3DgJ0ucru/EAeD5q0fPBsCFTyiXEcm7DOtGurElnWYGKaV5G8eaQrWgctrNdvGViQJUiOryTHCRw8X8b6PRQ=="
        "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVApYUD+ZqsxKBNcYInyjIrkE4NW+5h+LQvwyIIJxJJ42mKYzJSOtSpO6OJNKyqgGwmOeq7kphq4Bb9Eo6rZrqVEPk3FxAPtaqOZCUjv7uF5MD9wjDA1PmuJ/A5SoLz8lBWrOMiP5IMezgIsqQKPQTJ4BxOdx1a/Foj1BZEkqMS5mDiLbUA8+OPX3mditJfBqWVAlVj+zpiuQ/NhcynLlpp1TPudY/X0PYREttylozBnvuWoCImT3JQUApPFhPOBGr1W7OtScigA5wsFIlQ0lIlJ0ufvA6xsWiQfih2jh4k68F+nrkUCK7sRQ4xQ61uaI+Z1JayFmOt5UuOcY3AF+t6Fs+AGPVQPpnvMOZkbcNKqKIRNo3spBn2aDjQNgsVGAGot09dZu0Amy8cir4lA1TcR3+Ytx8mIb1fVPBnWZNDTmCiCvc+QLKsISAz1ScrGV+vrhgnkLNxgu9CbSujHe5Cq1bchzMzt5mAWVnqXuoCLH5bXde7quR4j2v4Dkb9cj/AEwmeQWXO9a3DPAPKPu0VWTWvItgaOqBS0/+sT2Era4RKmURoG/ZGxbKvm7nV8QBEUeZNCySs6GLXUHNFE/LN4ELi9Yr+8VIUze5XQARSdNqeK5Sr2ht6OFHnlZ5KIvQkVTFGtr//K1nI0Vos3aXXQBf3liMmC/GtEBI9xxbBXXbEHvRSA3C4AFIO4QADYXX1Rs3hVI8aIOm8O++D+HlWQABcegEPGTQFa7Bca5q8djIGUhjbPVy1qK1kjg5F9Q/LQrDN370+nrX9VfA8XALULvzbzdreYq/tLQn3cEfSHm4h5p/QgQVApqz71Icf/7PDy+hSB73GcFvmgnFHUxE3aMA/bAgqToh0QhY8g4UuwSDoVZ+WRLz+EmKeqUvwk7zXo6/gUmIKlHjX6NLambAKuMfqg/UBphzriqdntZivLhb4t4pswHvpZII9sxohgpxzdCtZAuz4AaUAtFEqEeuNOthOBQFa54e5UMh97UyG1CSyKk1kdzifCZ4frOvIVME5xwygXIAFLM9C5HaI0qll3FjYxTMx9jeqI2n1IsQTizs07vqj8y1eygrrcluXX97eXxeF/cAy2GzKOwFy2r8q/mxmpXYMdV+Y8CZPKebzrc3nwOCR6yLML7Bj7+ZLLjVEJ/BQ/TZQZMbJvX+IdbuQF3lIY8EuGFsSOnKRW3MKMfVRZsBpqMnHHAP3jrDYsxcJQfideHTS9C+1IoTFLU1TdyiEO3CYYkOhVwgaYoKxx6PzG7FAMWiifxi+Jbs7p0o5eMYc+tjGk3zB9NzXQjhhpuPzVpruAUYxDXpnJ7GqRC8nDKMmQkbv/j1dv5bNks2N3nTOvYTJrD13g7fp9jw7BDokj9hnLGfoymtqwyhcado6f71SAYFKm+qJmgPbtgEmoTxsIJ9v+QnR63TMkKjJfb0OTzeWmX9xfE0rpMYugF2EKOnyOwB4IM9bgX8Mo/4zgfRQB+AEEhkMHlEj9IQLbc1ES1wNXjTpv9YASlBvKiZIScGPwoX8rFUZScdLg6PzLqoiR45GJG+YnygD5zXQbQ/J7wIuCldHQeFklZbMJZedQrOd+DhWQY84NpuimQpYnvCbvTgEmmq4o9FfNTPbGF+vTThqYknFuASdClScZfu+qWAAKicrY+ji651xsWi6wEku5ZCeEpe3Y9O0IL6YFmDT/vwO1j0XlPrX5HsgOX76ZwucmjwiLsjCMIouhsc1puSNdZ0s/oZt2ucYcaIu9+sWRfdiEE2YrU1B4gIMPd9xoAVCv5Nb+WkkUK3oNs6n"
      ];
      ageKey = "age1pq14dc4uwmuxgsyt3gcgzg4tgm53dvykpph2aucj5pm6qk8z4vw2xncl6f9jv4xwwdgrr9dc360gaf4v5nnw03h399k25nzut9xvfeqwksphvwjdv7tfsquyc6rz8jsnvux4lky306wz9tuhjsmxs4mq8th2hxmgw85yt8llccg5ym2sfcu5cxzg4u5vhqh6eu5jssnc8ypfzgdzjfnselz7jghahj5austp9y3ycwtmgzrmryafycfhxmrh3rmvg7pfxeudxcnjpeurv8ugzpevfckg2zytuscx64ght0myjpnyam292zp3ct82esjhj42gapwzm8jmwp36dnpr3exgrpsnt4h2xwn7cp89utmjnugkugvrhm5c6qchdss8z5q7gdkg0w5ph57522cw3adka5a8wa6u7x9sg02vvrttzgtpf54rzvzkw9enwdejvmfzws5w0x8rlehca3q3zsxf9tz77hm98zl02432kvg0zhgxfp569p0ra7ggaf6em6xwkmpwdunz4alupcrj34fecemh6t4wz446c7vx3tr32yt6dse3c9hz6lrpxh7hpxtze3j6eghv6uvx6rpwfmxuc2n4qprx69e9veesk7wtp3cguxdnnshxd2hysf2vdu5279qhy9l57nphev3wcd7yftrwcrx32wqc5zczl7406fngn2lvpgp2um7tk6524jt34a94tyt4su3jw5hyh65ppj5zg9wfnx6668uxcpy9vd8pmk68uxw3f0dq244m44t5xeqxr7jkdy6krs3px9nx2z4padccgjxrfe2hne2zdz2zx3k5g3t2r9mj0k9pzrapjxm46qt5lecvtejr9z8zaqy2094d3ynqheng6cvqy6mzgqg3wl2dy9y6pvckmps07wskgdhsyglmtpequs9j2jmzmcetsn92f542yrvy47tv9grz4qage3k9fs6f9umv5dcf3t9xnn849haqw8dctqk9jy5hqxu4ver4v8zgzkge6vhlg228sf2np3vfgdp8vdxfzrhtl5usmqkpw4tsjkz7c36ncp0y92y974f5ere2crgcec9ax458a3yst559yfv50ceu4szz56qd4trvyw2h2v50yke23x9rajf7qkt3rtevedgegvfqy67p5m0xe5m7kqtvle6jzppscseay50u0dmxtl48sndkfxmrjm3leuhjkqf8d8r83kpycc2xqlwgjgjyhs5xxcuq78fpzmdyk568ydyy7xghdm3jtt94j50r9d8sc2zukupf8eeqylevtpncm8l0jpqf3etj8d9qad8dqtxq6dfk6axmqvs8rcrp7py50ttszkntkz4t6qr4eaystdxg590k4qljwz7492qz2kv4ncptw4zs9kl64cq34exh66hch9ehtq07e30swelm9wfmxjss3mcnjzdqlq7uas927r4yceenkr69pk42whss679kmm8vw3tfh6x32zzs4zv4mqfravk0fntqstdnqq6z4arfystkufyg48q2h2asng7w5qxuq43mpv8hf25qhg4hssnsly9f445j23yswr3zgc3yqfucsk9qmz8f8ruz40vhjf9cwc4ywrgvcsq2vkgzyuxrsl08wg3adaqr6esdp2jeazc8cxscfzhhg30w2qpkfqxyemux35027ffqx6sgszt7e94jucfs55gvs74szks2s28d76ulftv0tqg5hra8dea2ay39htfm7ynga2gzm3wrxvaesesy4pk6k6jk6vuxxlucc35z24s25tsx8k5dzc0407cgau0afnqxm2zg29nxdn5q04hdpxzgu57napfgkg59jftk0jqdz233myt77hkshhucz68gcgvve3eydt5xxgvqlg4g7zxfvf2ahssfsa9m4y76jd3hllt24k84v090stgpfhxdak6syw08gxsk4agy4g0zy0vmv5c";
    };
    BrightFalls = {
      principal = "brightfalls";
      user = "matteo";
      lan = "brightfalls.home.internal";
      tailscale = "brightfalls-ts.walrus-draconis.ts.net";
      port = 1788;
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFhrAwaSAjKS/FLYRZRNkgpRn8gZECa+Sc0t32gENbv1";
      hostKeys = [
        "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBAQPLCZ0f959Rz+acX9Iq2E0uwUN8bdB6FfNLBSkhxlVmJVy1c97m2VUFZLd0KPugt6KKA2hI3Lvl8ls8+0DNeH2OKwgTXG1I9uL6U+fFqRuLTpnp581BlQJOGFLvNOJ9A=="
        "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVAE9BGPzFrjQa1xOloAgkfuvyHnEseYhn1pljE8j1IbL5O4jW9vQ8IVlNZnS0xC2NyNySar/FBU6SxTptuhcqkPucCPgylseV9TvkjrBjzkcPiCr6k0MIcLmfrb7OaL07DvgvzrnqWEc67jAojljY1P+0FViXOPkRxVcEeD4GQNrEoK2SL0xfvD8k7WvaMlOL7qQsU/zjTLMbtnHFHBilWjRdDIQ25jrDnkq+2cQmWx9rHcAH0tgUYM86YnM6ZtSj1sBYOkF3SbcX5VyBJD5Vc3nmHu2t7nqEKY3GvCAFheLlFOCkZoTHxKnf4bqsFV0eS25hQ9QwNpYrvgfBwK2FfOrpvtUUFqFQRRGbNVxD7jQIQU3j6dFap0tULBItEWkX4irCK3nUA8thzX0o5xFeaW+Uw6Kt94TPZe3Cpzr4WNtuXbk8U1jiSZ/Rc8E4OVTaebPu8RjMjhvb277xFYbG/2NNIy94xF/TvNuS8G2cTHjBpLD4AbK8mrJ6BxVHnB/Xo/bZfvq/+OMH66W+rzVMcneh8Erg4SZHkuUZ+AKlLZVmubIC1GzccOQmfMgsa+TdcdHCIFnuGrUSRY9mnAsqrDkRSoXYlnU37daMVr0VNRqAsG0nAG/XIVhb+4Svy6bcxTH3496zCrsqLHAph7LlNLjIDLSq3tLWPalZVMM+TuibxWBXcLyDtuwixiCptAjD5DfLasu646t5MhPB9omwTyobB+WQn4e/Wscy1AOSuLzdccDtbHUjP0tMMB+ftXLuendjmBKQ2Xohq+Dnsi/BL9RQ4mfeVVNN4ujv/lzKUWs8I7QIBqLtq9CmcEC7lf/gJwVkfTBoThEGbB6/+H1r6uE9MJaiwgXqVuqc+XbuKYtPdmsIsaxhaL3fWf1CwZ962ldM2VBNijSAJ69n59a9+Hag++0q84osz9JA5H5WbyQnZQ6DdMQOeEU/oaOzTjMGc9G7I95N290kDz6W9TY3H/CQi3/eSG698PT0KJeThJ+rVEaLfoYs8b8kDJzI//V9QBRHiYqaHWvN0qBwf7idGKvVgsi/cnNISNJ63yvG55ERPcf9NDEJMSQ6LHSliUNNF3AsgCEE98pqLJ/UWtQepHxxYkdWqQA+syhkKwWV4PjuWwGlZ1+HrclYBdnqZOyztNIUwD9OenbBy2T7bByrgYcPGhHwBDmKt1GxuoNFO2yBTox5c4ndXQq3HMPD1rQczmHwpB+0vOzgiMGa3jQGgdqBgcB+FEIDNQkodtpW2BFbNOLPcnig5pOi83cM/A+fZz9NEqs/H9ejJGPw1Cdkgdwvwkkt7O0iKTl9IITQQfdOkwisrvFQd9psGhSKj+lgJaEx30OxuUN1Ih6e/0VY+9uafNuRb+one62qoevuXsBJd5Z6rvNgl+nreLU1n3OHW1NVGR2P9Wm30M8EfVhbno4Vs1kNp8/D7T2k+CH7SKCzOFXLD67WuzwSkZNampBuxAQGHpU538c+m8R6/6thpvGrpJanDg8Ucb18DdgWvNza3fjslUcRy/KFMbL5ro4857PyYPq4i7FBBzM+6IBbdZ6BU5USji3pjajgJH3OQlWQ0+Iw+V4QOkKS+mtal/b2QampAutpMA4XYQe4pKggQzhHmMuyKJ4wUnvyMLNioshVPPgWeuIYkSJCRC4AEXZ7SCqpwTUfxw3qeKiUzqJ9dj5rI/OwxY1JpU3+/HUoI2vEWurhAykQky+SZqwSj+QXxesRACwqC5xWr7UncVptbGKlIOtHWnQKE4wl6Y1Yp5Jfx4vTOYJPAir/L9srJfD4m"
      ];
      initrd = {
        port = 2222;
        hostKeys = [
          "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBOXw5KSLou5ia98Hp4PiJJMT98HLPsp8NeXkdNyKxJeJbEsKbT+HkJ4DGnoNlDJfiDMDl70ndbWv95AohrYMEvv63MqkKzRhMzPNuESIfYVHof8huBrsabUHLvpkEhYK9g=="
        ];
      };
      ageKey = "age1pq1uuvklq32jwuuy6pcmj5l3444xve38f2gc7qhkvgkgeuw7sckp393e9j3yehkgsrvuvuaycglaacqhksuzfywwnntjkx83gj2wtzv39rpgjkey776v9qqr7n4092tntjzfs9wjmj58jzc33wv43ye06u9c0cxn0u4kkzp2fvkmc5tf2ngc2gy42jau4dxafvy07nucnmf50h2pp5nlnzckg4vy2k9w7hejsjj2ntjeyxrl6fmr74gff0mrhj9fyfjk2k02dzspwehyntyhhakcm53eqwa0f9ea79ulqaywhp3t9ud74g0s97pzgu476j2e6hv246lfj0269rdyk723vcg300tw2zka3c86p9gf0kfhxfn9z87hvgt3z7p9adrf3fkek3x32mz8d30eqvcjpan7pgmp6tjtnhg2nw4a3t8wpkxuj9k2xrmn6r32t87j5eq4zpecjuq2jr8y3hdvkdx3ql2tedf5mdu7u5p37dgpdzsc58klvclxdnx0qqvwrqmvy8lq8pcc7ph4l29th6nnt6vpv89zpuwvvgquhcnfkaxn9xdh35p76hasdsln5e5gccfdwrvxhgslzu0tdv4skqtfy8nfkjpwwny2cy3d9a2mu56esjphy0cgxjqlv3rdddskgn6nwvyhpxr4rjd0dv6cyfl4hy6q2keq5l6kuac0yseu34suzr8v2jm09veczqwkjwjtgdclsmkvadn38pq32xpmgre5sylnruhxta4fh4czllkrpwu6jf5zarg3c2eczmnyatn4yd0amqd9hevdpcuc6crnv6jqd5jduwpckuuxtsy00teegffyffjtyj0rxctar2zcj9tj8s2dqrhms494g2ttrnhjel3h0yfdqd6vaeka7998994w2y2wl4ywj6zm2r2m7kxh5vtk7j7x9tzgpy5z3d8625fwn4x2x57xecu6myulppkntrfhyqjjgnrcqlrnqawgxcs7vrt4r0shwsq2ls4s4ymsyt7v5f884fytqp9tp2drpqyq3r936e8vwyh9eud00fnd9426y529tr9lzfcxuwcwp85mff32fqrae3kufpmcn6atwk6d3jwgkdr76pgfu8rfp980w6drjtcvgz4sdcqy5jxd4fl5fywgdx98j95cdnn25em0020snaf6qksfdwr22pz0gv2yn99fzuurgjjqfdxlaeth7r8nzugyj7hn3ftxfppxypydvzhts84njfhy9fgz9zcxcts3pg6g06cgj4trsjth6k0hm32ylvc4zetffjw54lm58z3e8z5zkn4jzfadrswmdqv4u96wnfn408vd8lunwelzqr9vkvgpfvjs6juwxs2sh73l8yld2cgmldp88rkr2qknyv84wfsnkkxwvne8gkuvkpwydq666xs4nqhc63zznphyjtqzlqs6jr5fctmhdz4cqr4dga3xsw4x6fwumxgfeqna5sgjf5t9853pjy2z8ryqpuyqkpkqnv8k6w9xp8lxyuytnvz3yn4wfwvextgkdylxku48p946rt3zx6e4yteen8x2yyytpvzmvfgezeltvttdqxfhyj9pu9rt0vukhv309eekq9afawq02r2sk02cyut2cj7cfkdzxs8wt3p6ejqzk90cm65py64mpd085t5ljvyep20fwmwgkrjaaykn7zjlm3ggwrkz9kn27puwc4nrukxm5yns29f8d60syksa758ezpf89aynt2rnjza99ngfurxmg9m9ekchnatvqvtpzfll42q8j3p55u257n2s33as3xs79jt5gpcuwxfpss5rrdq7d2pse35jjxf2up2dy742gs4rnq8k466lk05flps7kwxgusgjac8e5vw3jdm36p9ny4uuqxcak65m8za2pkwdkfke34ckmf3de6g8nj0stm6yzr4s7yc2p0yqt3az3a89snauzlw";
    };
    CauldronLake = {
      principal = "cauldronlake";
      user = "matteo";
      lan = "cauldronlake.home.internal";
      tailscale = "cauldronlake-ts.walrus-draconis.ts.net";
      port = 1788;
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINkgSpyZfE5qloOO4wZRqdzle40Z/f09qWjIZklJ0ftm";
      hostKeys = [
        "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBPBSSGQA817Cjhx1WHVt3ecoocjqZcqdJKUhLgvzfYShmI0RkcndbfZuP56yUW6M+ZvLoGnppNoXglcgQM8Em/2OubD74RaWDMDX5RGDkG9bmKIhEs42N/+7wAFcZ06yAg=="
        "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVA4aKN/E7vRV4xoDZmCmgtNyobgsdZnIurzQb7Ewa1Fb0aF/NCoW4gN0dzj3A++kKdC5Wdg2kixcYxbIyowGLe0ldFc2vqaomXJGg2YgdBRIwPvyYeyEvHvG8D33rgEpV4E6DE4+aDp/DCF2jCbvn21jEpZuZ0e+cnqbCmhY3r0W3tT5ukXHduv7PJEhw1PTslC6Se6dGmhoM1vXmln7Lu7wTVEQody0giFXamdAkxxOYDlPw3G9R3Gr3ixQof9pM0SoJ6XHAJf551HbUuTnG3lWv5RZEP9kKYJdp6H5JHlhVposaLyJrApRPUXCUztu/m9s4sifv8xsyACFp3cNkKm91wvLmXIv6CIDlasPMx1hkUlZBfXNg5wlqxsFnAW5jwuvpzUOcPEkRuo7+UxSrvBGIVGbriuCL0SMz+tclY5PXr8d0ybfa2AAszjAJYog65DWx/IaiHag7WXvocQwRjBuEkeJht2ybBw1GyDIGim/EXdJ0bKpA6pV2gSF0o0TRi0dSdAZjZkpUgJX7A8R2XSuKELkBkEqnjJ4YYelz1vTVDSPCQ8OqoPid3gnd5EYQKtdKoykj5o8rVBsIjHwPgPuLrXlL01ZE2kxWsQ1L8WO+VN9PBbJwuGTw97k3Nw49WMMFKEAKhYt9FatGIG8j03qSOb3Rxy9QKmcaAd21F43YG8Yv1U1sWEf/kJ+Aj2/kII65yKCqULhvqXu7xh9GRlJsz3zJciaxVj62Dg+TnGtJapVK6jRrQdGMTPROUeoBjWX4sNXRI0EYy+M6oKkGic1p/OKwQ5PFQjbAo/Yr5+sxXBQ96COelaz2NEbDt8KT0b7fGj/jWKedxHwj/zp/lFkaQLMqw5zJGGcxRiZSTx0pdMBk/Gk8iy/FYw2IvtYwCjOkpMnj8wF0l4nZznz776IyfOXEbz5rzi2GxwMCvtyCc3FsuLg6fWkMe8V+ecd6Dg9UudPMLKuoIiV2Uf3C2rP8jy78a1cjNqSICflH7JvLBYrP5EXPkYDtxSLpjmsZsMn0gsAz/LIv1iehf5ABFKFtMWA/TE69GrMVvMJ5U6psqa/naiE34mLOgDHXlN+KDH3YtywfcS0rnkOol/PAnWzFQzLsnkBjwtX8TkuVnzbP76gbP/uuw6LuceTBCytELYqxE4AOWiCMbs0J+GyU8vSHjCFcSW+6u1MhQhhUoFdFNcFrTt3baTGDr1RVg8W8hW4v5kRqF6CtN5ZCGx12FqtdkctLQC7ep1Hiogle5yRfvYdCpOh8jKTtBqKCPVQ1SAlLNBxwCjM/U6d7uARBMKAbckeApK40LacCF27vy4br8bros43NxsLcoteUpfdaEJ5vGTfm38VmCfcZp8NoaZBuZhsiqBjs9B7Ac3re1klJhbRbktbL0Vpr310BTdV66ylR/S8ZnB2SDfCAdEoheVCO8ioyIp5wo+asjhJPeSX8n7kFx+1pgozDcFhK/1dN/VIa0OetNYraoWGRvCkQsEYThzhPasZYApyUi1NArnRbU83OS0u7mDnaz8OQKKXEWeTXKzUhadn0IagIcwSK/EO5BjbW+cJO/Jfi1Fxu4QjG+pg8m+O44li7fbGunEp8c6ucxXbhcB1C3n53SJ4f1vteW57ZbamEIt7FQHNZatyIf5cOXypDbPN/14eIj6+8a/0woWqHV3qKXUKziNg9Uliuqc0Otat/CfIpjOPKInBDpMwc0nmldBMC7hjgA5gPckCKoCF8dI5sUdC1431/Ec4o3+6QXZYfE018S0ExZroa1L1HX+Bh6zzvk2VEBCLW7"
      ];
    };
    NightSprings = {
      principal = "nightsprings";
      user = "matteo";
      lan = "nightsprings.home.internal";
      tailscale = "nightsprings-ts.walrus-draconis.ts.net";
      # macOS sshd is socket-activated by launchd on 22; sshd_config Port is ignored.
      port = 22;
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPN4uiOzzFtelR6mzxIqRKG8PArHchOqL0U844UZSet4";
      hostKeys = [
        "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBMh1HgKfVFjlgoe67cydif43qgUgm0P3lTd0EahzpJ1JYbD6YqXchWF3g0Lk5iLHmApZb2GXQR+LauhQi7J/cOKu4KA3RBF0ZpOI6uSO4TomC0gDMaCKc5LW8P0oV/qpVQ=="
      ];
      ageKey = "age1pq1yajewalp4wm090ngj9rt7z9uula2gsh954l757n44zse6f986sgn326gxyzlvr6fqajgchqasg2he76qw7rvy0r5d96z70xzzg4kf7vtjy4m5xv9nzqd0xg07ws2kda9zetjk5ecwepl9ggvt0e986zzey5nedn8qftd5gkptemzfzuqf0sgxs5tyxh7wsz7xjquhkqxh8z0w4qp42x58nyewujtu97yddw53ghnqf9t6zps0894pm63naaszzwxyjzteakpnlw8nvp2j4nfq9uc5c5ls5dwhpggnhwkdzu655hdqdawzp2z3cdv5mq654lqzxts2lzx5sydx649gtnq52l3zkxyjxhynaf8eu59adfnywgrf0vua3qvfem5pg9935w6nlj8nq37asctxdmtshtcxfnjvptdpn2c6gsdqcpxackte0whg985tfqcz0q84myhh6d2xd4e8sk4q35wwfqyegvhhvuf3lfc04jtxu0j509aps92n6mtpmwgs789e8ku6x7alcq3pvzkvqsvyx3ne02v92xhxscpxw6hzep4rteackvfc6zsy7vunvjzymqssjxufjud8xe0yxenpykgg7h2fj70j8pz6wskqzrzmuuc49f2eee9v8ehkylz0u2v9kkxqcycw8k5ghnp0s5c5kxfe2afk6fgqjm7yv0adxantds9jazg02xn8gav5nu5g8qy4wektugea6kmkxz8txr6s64y3wwpqq4rzg6vpzxhpw6dkph0s2q0lxp4983gjqyyzt0d9fnfqhpt9d2r0f3h24jsnwpljdcgywpujhfexhg6v8y4j03xydx5m9tsc3dt8w5y3v0u20yf2glwrsyer7v2alyrglzzngfus5rw2erdjne69hnxfq4rfts029ff26x8le5zqryjhg9yx9gey4ats5zuqcpvf2m25yepztc39v2g6aqs4ujqyxrgg5xvchu8l9wtxtprvnam2nfjtqfwxkxcja8jjqrmxxg5lw0sss7pqzlu52wqfv9q9kq55qr2wf9dc7jfc425uwsjalnpv84rtca84ftjdvsk9xn3j73ny4k8cqkwcctketzr7zf634d2lamexpfgsl4dkdktyvnlqte3c8wzq4nl50yqmv86cw6zqjy8mghufxwr32r957a7qgwt2jj3nqrfpvuz8zqexppd3kfv57f32l3cgpdjgsm8z3ncz0r0efwyamzcpedgwx2hc4zjjv4yzgzrnkyzrt65d3kpjuprszu8us3zzlzccekn2n925fmsuuvkqcpr30esnq65sseqljy3u9cnhm5zj7q2xs7azmqlu3jpvvcpysj43prhfaq79tujzy2lzey2q2dzxkj6yeqfp8kygushv2shqttjaupk44q0v5cd2qs2eutkyw78m9rctgys35rmjah04scgjqseht4fnxcfsvytps2ghy6nkcmr5k6j58ads64tdd0dczj9xvfmcg5mqsxg5zpw0walklxrca56xddkrfpnx5jh3qymnc9ezmwxj0645fxey74nzzvrkj3klws8m8amdlzes8ka49tm6javmkd6deu2t99rsmxcq3aqh4gas63t7ewmcadhqvdjry8tgjznkjpmhm9xr5p04x7ekex9w8qf2vatpuy28jnqerup5qymgud00tqhx3ugyc3y2vv5whqs3s9ywqxfh6yn36z3ygj2tdqxduq0ulrgv4rqt28ur877kzq54esesuuskdsyfjz2gjpcus3uxp6m77ngqzz3p3xj88c48pw63c2jhzymw0vfr5pkdzrz5ffzeeatsd92x0uhcnklvjrgep6rvpw3ngdkfupngt2v4crwagdlxrfunmlu0vy8tew3mwresy6z25z8h28dfca3mfq436406lq8qfkmfez8gyurpssg5tx5vut64q7h9crer52q";
    };
    # The same Mac booted into Aurora NixOS: its own host key, names and
    # principal, so either OS can be pinned and reached.
    "NightSprings-NixOS" = {
      principal = "nightsprings-nixos";
      user = "matteo";
      lan = "nightsprings-nixos.home.internal";
      tailscale = "nightsprings-nixos-ts.walrus-draconis.ts.net";
      port = 1788;
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBUAmaRpE2ircqjO1wpYqfJgb0iItS2ALa6UEsWhq6lA";
      hostKeys = [
        "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBMO2dtxwy3W81sDOs4fhMbNFsStrKCRQDxbh2F5qnyGZnmLojr30XEN/laEXagrh1kDaF530Q4AMR6BHjVedsMgQdsNm+YRNufxmK9gmRiLX3WzDJTg9a1fgPSuuAPKQCQ=="
        "ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVANouq2y+8r8QenALtmeeV0CVxT8ip5ct/xXKV3FXOSGUtce2wQnFu5QqoZsMI1DKwPfCu8m5DJbjBukvbd0LBU26lOTX3Atc/T3S0X1qdvYzoVrDIJ77nlhiCZ8k5k4m3eK2ne9FP5/W6TohOsQb0D3vIQW2v3HGbFsWgVFUUBTBjhHEqy6rRR0NIwJA+d34WNBiORp8X20+tEkFoWovRhxUuOwzJfVBXojZQsSf+g8zgjC15lUfCDTdfoeO0N1DHbW4dt0cCtsvLTtPRQBsYMY8gv6y0cuGv3U5X+UPqnEXoS15vx40iqmYM/rbH3ztIIN14luiwTSpzcnR5ltHUIX4xcU59TXS+vkdF8T/P9+i/Chz//CyF2HDcMiiFN7HJHSVOOgqacJPAefR2VMX8yJX4YZxvE9TgzlB771zhuVvUL6LPs6u/LzNCAkWPlDVdBc8nx4fShZS/LMCx4jrDUgZm0BtuedbRiAr2QquicmJtQbKynK+c9fbODKxud2cKhRm93SNlOhqVAB5lWefbt2Z3xNoCyxUsCln6YPOZLpYwuT+vg69sPw1mQkXtohKDcd3mdNIohCDMqY+cvAvlHGrUZW+mnLO+0Jo4GgBxiEbCI0LcxRqZpmirMuXPUPit9HNDclKsU5npUlCZkoNRHQEhgAArxo8k6vq3KUZqmssEeSIitfcLcbDXs/fvo8ionTkwHkJ9khGY/rTNhUUrwEFRT+/y/FsNeBlFKi1GibFyRPpmug7SdVjDAJviKIbwh5YCg5hjj7UNdpPUQ26B0DtnWs93PKleWB43MdubdfpF6eVeUcBgyn+n7z503KWJ4ecqqgwM6T5iMmdFBDkuZfD54V/puZKnA6V9RPNNiUDe05jiap98/Lzz0Xsynj8oyXVBpcv4E3Ssa8Sm82ennlWoF9CAmyd6lvyfhR9Rwf51YWj1M91BSLcMOzzxP3D387z+1ciYubZtwYJ+AS/gIAuyiqnd3s0nnklNDRKCXbXbPW6bLr1BJIh2DXnf4LcrgDjc8OXv0Y2P8ZbVrZnc0LlxeieaMBrwn+udvrhQtTiX1LxcTX0xuW6Yg7/WFADSwAgY4cIUUuAWuuhryvLdotG6vw/64HNHCT++ubaP9Ha7eePUGOSUuBk1NXGRPeEA5mWB24gJvuURojWzBV5Pl8AJrnk80UmUBUJ0fhSZeIlo1ahrBMbc7A3XllNX4krl2dQCHZ6vZpGl0Sxva35sIEhoze8kQ48+c0+Odalv5R7BxcOj0MGaQOamtTM+/aITIrbP363czhbd18BrkFH1yYBJEP1M1TmtsVLqBvnfrglZoWucHLeAXzrVsOgmQ+FAZ+Fn8Ryux3fMFuIvtMEjFmCV37seZILNCXj9uekgs0VpiswNFQrE0t3JxBx0KF+p6m4WJAhml8jEp6HAVlI7K57zThFIXLdDPobv5FKNJbSPc/TEYCsIsmIOcJnkKk/vhB3dQSwmCZaczPakxVJ7KwNsyPG/uBv5UIvjC4tOtn37pM0+WvLo90eyTcj8AAWLQQVBwzH2YxJ9C5l72Qz/08fc/3NRGKl+Xe4J9G/iFNVHJFU81nrkGHBS3a8D84yxC1tC0BZDzfqtM7N1m/976YaZ2XH/aCatp3PzEHVv0Bk25EYZrq5udaE+5eVEl9XxOS1RNhtJi1HBK1J9i8V8LkSMuvFQyJb3VtA25HJ55mQ1Bai6QwsWdlOMrSgez2vt575YNdBeJN/tzT0JckoqG5wFx58CRuQJQ5ivIPHfQ8QFZLcpma0Ht3OkClE1p2D1"
      ];
      ageKey = "age1pq1r353tpcnpas7sg6gy48azzytj82qv8u34c0zt0vplqq2633s0ftyap9z3ha6vqnv4xcuw297v3m357sr3g2fxsva92jrnpvknqvgy09kxzeynj5qndx4uw4f34nh06npq8rcxsxsr0rx5zj2f95nyvzp5dc9xrl52wchx6mt6z664lwez74w23ypmz4mjxaj5umhu3zh2pgyfv7gu43j6sfwllspdxaz0qhsk8sw5d0q9gp6fkrnhtej388hcwlc0zu9ffcauqdjxlw2pvs9enacqqy9gynw0nvm4zkx3kxqx2e2wfawrxcl8wd40n8fg8mmt3889qnvv2yafs6vfsgzdskkdp9xmpk4hk7w9kjj0wszzw8m2gjcpdal6dvhskwtakp8gmyjzrv9wwpxstq6lyu9u6wxtpknwpmzqprss2ra3u9u7kdjj2xch0chswvcsfrfz4cnc4nqk2nacklmfvd775p3z7ceevn2cx4fgy5jc08mmdm2l4nrywprnedf80r2lve2ruppsq4ckvx4p50t0d0hfd3at7dhaptxqzrzttycq44z53sl2jnveyw2d5k6tjdxsvux6dg0t9cwazsux63xnaajzpn4t2mk8hyzcskxk5jtwx005hq9znpt6emzpxvr7qwnr6qhgmh0n3z84fep7a2vesdfpssq53s0tj59ee2cyutq9p52c4dcgffx3qhyrhy475u6ckwyg9h6fg9eyty699zp8qere5csgcctjz3fps842vvpvruyw8cpgd9hxw3d0yw8w6a2d868ktpueyg759hv82u2g4eh86urqar9fgzn02mvq7eu26mt62tqw04vf8w5svqec9ngpvsnu36z5h33e4gmzax9wgr8qjfjh2eg7uh48jwhjx7x3grshsw0lluk4kakzdlwv22ry4hrpsja02kp0p5506tsk666adsyvxu9p36k2yj2se5lh8h8ktpdyqxrym5xflh8qg2z9xanewtx63k27ts42ermecff3dn280rw47fed9e6v9fcw0er99w6asrgh5gxjc7flvs2nk65cy70rxev8y5zxt2klnnjx2yuhrpgly2wpz6m7cr2cd2y2esgjp80hy6a3q7d4yqcyufxtdkukwv4ndk7d4ysw29uwr22vjm2npt5srqeu3u4a2jkcrjm3ullzj8ywvcc829h47zspxdvwkw8rf70gzgqyjxr2dmng8pqzljny4kj7z4ekyzc38pyfvukpadvze6ckt88cqvde97f8r0944ugqjzypf6v8jkqsaxxvavzcw5uvf4f3pyrcep33cfhqhr5vp3752r5gfhkvpjc8hnt2aekgqjxje30kjqx0l99m54xrzftv0y5j8f8tzx66qe4h0qspdygp9qmk5kj82vv6grl0maeyt3m3qssjv86749k5cyzj6590fa22ed5wv87x9ju08xqvrdxxgqv9p4kstlcu9cue6yknqmf34p3kwuus2yzyysyzw3qz3dvgxp4xy33kp2l7deyapnlkv6tzwepnmrfgn6mu980wva3d0t43dmze5sjq9gq7evy34tm5jug77qc00a9smqwkf028kfx7vmecrs8qcvrtpv6vd4pdpndz4dh27ajxdxav3zzx4m776tj7m5n6d9ur2c33rc452939963qssc2v4g3v6wkyy4npqcppmqdj7xs5xt3uc04vgwz5qgvsjmveafqqnsd3m0xdl0tqwvegnv4ddv7ltxx8rd2przvzg7hx3fekz5qsngr4zrsm7n4vmun54ej8z223e5vhjkn2fpwvpq2j9wlunc3774rdjkz64g5dytr4nzj9ekxz7l55jjl56ppeyxl7s92asmgj03pkcgffl863wzhlde60jkucapc826s3lv8kqrjezpr9sq98kp8cxdr7m37dfykufqpvksf4u0";
    };
    # Source only, no sshd: the work MDM (Kandji) turns Remote Login back off
    # every ~15 minutes.
    WorkLaptop = {
      principal = "worklaptop";
      lanOnly = true;
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPtM6cXF6v03BIDdYeMYUHuuoLljzT2Lx+judeJSag8c";
      ageKey = "age1pq16nv264h4csqepdax93eqkqp67udukn0svw24pr2lpf786trry2dkrjjy27ayywqr82xfsxv3xp3exaaxwv8axrdhfjup7zfhvm4unkyjgl9rhxl3xuwsexeyykw89wl9vrv4vavr6prqxufljl2n4a7u2w8tpfunk532cs6jaqpkarmnxyaxsj5gvsy9vepde0mscum8ccvpwwte42frufpn95z6sr9xxh8usvhhquph7a2zxyg9u0l3f0ukg5xc8y4qdspncntgacu44l5kyae7a3mc0ju7gnaf2tefyqdyv0h44xyqydnw43axm5qrzlsd8t7xr9puketkpryp3vug88dkww9rc2nsrgmmzwex798fjyc6nrj4xy7m4v5xrhc3nfj55xg0yndphppvre5dze9g4q42s9xefv57hqnh3kydpxpqwx99xap0fq0933qhk3m3k57p6pl5gh98f3m3zwl3f7m5exc38ms8wytcjpsd76ck309wzqqqnzrgqzfsw9qtqn9u2q5j7zakxr0xp82pe9ll54m7zx68smgxy9zz9psw9xmls54rcgchjzvuhv6936tgxmeldgsc86e2snnx62vqde449vtwt8rk4z4cp45fqrq2wrtx30ddaw2pxy3n3mdxsfzufwzx2y9pa3zdpfvpek5keg6sn5mx5sh5tdpf2as8uh3zn8vghxh5zxhlp259lfv7dfc697r68nfs9dq36qr4qff86x5rp37qxh5l089qjvy3yfs44t6t7jwn8l2znjjvg56udy7vgsp93twt04rwkfugrwkyzp43hdd4wsyuwf8z0xmcpqnr4ajmtcjem5rredr7ctfe9980vx6je9gqjslhfeud2wg3rpv24mpqpl79m6xc09ns0waa6kdp8su84cmmfrw69sr456lm9j02pu2d6hxvq4nm3qpdy0fh8ssjzpmuuuzmgapy27x4zv4um3aeq6y5r5szpt6mclw92a08czrn72fvf54tzcguesgkqjrmqfwz7dtz2h3zw84vwg2qgsmuy89d537pk36swzxmfhudjsgkyvl6fp648mxf2shzn0wtpdqudqgvj723nmfcs0tgg4v9r3fny37mmk93d5v6jmzgrw2c0ftavczgypufjf5vng03jnu4ydm22vwyvv4y3694nknk0lcyfdukxv7qd3ugzgngv2pg4qnpswk3jp7nncfx8yq9p6ry5h7f22ypwnp6n756q53qjyr4setzsud0vc76tu4eqpvepqrzqpcmy4kxkfm4fj9km4f9fq4zykjhpgl2ssvrvyg3h3jk4q8jc42agssz5rxnajqrqzjxuer5h95ewwl4fwudry7f8u9rp6e4cjg2576fz5hl6u6kct2fyx3h48kjhdyd9n8ajqtz34jsa6pefxcm8j6rzxsedyuwy529r28ghj63yjf3cwlg32df2we63ucr5r99s8tz42llyvmm6mvtaunr5324wm9uce49h24ylfjg6fzks4fg09ek4z8ktjpcmx4nu9ugwr6ch3l7hywjgp64ltfuah92gjfvf9497g3lrz5mjr26x37u006jddmzlph54c4af37tmehcfpdc4w0dly57qsna5g6rxlg957lx037pz9v3xa3h3hzuele3ctqmk3dhua3eu5s5d5q402f9sa9z24emqwqeksr6y9eycu0vk7xs0gn64f7nt5wyh62hqaugwp0zfna5k5975ky02sp6fgprgr7crnc3g9jxddum9pe8rmm54a4thnclv3wvpsee7rr9dxdmgnfrs08qlw20xc7p0za9vuck3skwet48efuwdvnscgx22h944fd4rauqmwg8tael33f3unnw6638g5y2uxyq5cww4lfdu9xzhv6pnmvllc3p52tjzf29k0g29dmfrxtsds3p9ywaz56nynlj";
    };
  };

  # source -> destinations it may log into.
  allow = {
    Nexus = [
      "BrightFalls"
      "NightSprings"
      "NightSprings-NixOS"
      "CauldronLake"
    ];
    BrightFalls = [
      "Nexus"
      "NightSprings"
      "NightSprings-NixOS"
      "CauldronLake"
    ];
    NightSprings = [
      "Nexus"
      "BrightFalls"
      "CauldronLake"
    ];
    "NightSprings-NixOS" = [
      "Nexus"
      "BrightFalls"
      "CauldronLake"
    ];
    CauldronLake = [
      "Nexus"
      "BrightFalls"
      "NightSprings"
      "NightSprings-NixOS"
    ];
    WorkLaptop = [
      "Nexus"
      "BrightFalls"
      "NightSprings"
      "NightSprings-NixOS"
      "CauldronLake"
    ];
  };

  # Cert key IDs (principals above) that every destination refuses, even
  # before their certs expire. Revokes all certs ever issued under that ID,
  # so remove the entry before re-adding a host with the same principal.
  revokedKeyIds = [ ];

  # Hybrid post-quantum key exchanges (ML-KEM-768 or sntrup761, each with
  # X25519): what a destination's sshd offers with custom.sshMesh.pqOnlyKex,
  # and what clients offer to mesh hosts, mesh-ca and github.com.
  pqKexAlgorithms = [
    "mlkem768x25519-sha256"
    "sntrup761x25519-sha512"
    "sntrup761x25519-sha512@openssh.com"
  ];

  # HostKeyAlgorithms clients send to mesh hosts (and BrightFalls' initrd):
  # only types pinned in hostKeys, so a connection never settles on an
  # unpinned Ed25519, P-256 or RSA host key. Apple's OpenSSH 10.5 rejects the
  # whole option if it names ssh-mldsa44-ed25519 ("Bad key types"), so
  # anything Apple's ssh reads lists P-384 only. Add ML-DSA on darwin once
  # macOS ships OpenSSH >= 10.6.
  # WAIT-FOR manual: none (checked 2026-12-04)
  hostKeyAlgorithms = {
    linux = [
      "ssh-mldsa44-ed25519"
      "ecdsa-sha2-nistp384"
    ];
    darwin = [ "ecdsa-sha2-nistp384" ];
  };
}
