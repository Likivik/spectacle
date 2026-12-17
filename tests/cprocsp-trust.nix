# CryptoPro CSP trust-store test.
#
# Boots a VM with the cprocsp aspect and asserts the declarative trust path:
#   - cprocsp-trust.service seeds the pinned CA certificates: 3 in mRoot
#     (Russian Trusted Root, Russian Trusted Sub, ГУЦ-2022) and the ФНС
#     intermediate in mCa;
#   - refresh-crl.sh installs a valid CRL from a file:// URL into mCa;
#   - a file that is not a CRL is skipped and leaves the previous copy;
#   - re-running with the same CRL skips it as "not newer";
#   - the daily timer exists (cprocsp-crl-refresh.timer).
#
# The device/token half cannot be tested here; this is the part that used to
# be installed by hand on serenity and vanished on reinstall.
{ pkgs, ... }:
let
  cprocspPkg = pkgs.callPackage ../pkgs/cprocsp { };
  certmgr = "${cprocspPkg}/bin/certmgr";
  refresh = "${cprocspPkg}/libexec/refresh-crl.sh";
  openssl = "${pkgs.openssl.bin}/bin/openssl";
  curl = "${pkgs.curl}/bin/curl";
  aspect = import ../modules/aspects/desktop/apps/firefox/cprocsp.nix {
    den = { };
    lib = pkgs.lib;
  };
in
pkgs.testers.nixosTest {
  name = "cprocsp-trust";

  nodes.machine = { ... }: {
    imports = [ aspect.den.aspects.cprocsp.nixos ];
    system.stateVersion = "25.11";
    environment.systemPackages = [ cprocspPkg pkgs.openssl ];
    # The CRL timer is network-only busywork in a VM; the service stays so it
    # can be started explicitly, the timer is what this test asserts on.
    services.cprocsp.crlRefresh = true;
  };

  testScript = ''
    REFRESH = "${refresh}"
    CERTMGR = "${certmgr}"
    OPENSSL = "${openssl}"
    CURL = "${curl}"

    def refresh(urls):
        cmd = (
            "CRL_PROTO='=file' CRL_URLS='" + urls + "' "
            + REFRESH + " " + CERTMGR + " /var/lib/cprocsp/crl " + OPENSSL + " " + CURL
        )
        return machine.succeed(cmd)

    start_all()
    machine.wait_for_unit("cprocsp-trust.service")
    machine.wait_for_unit("multi-user.target")

    roots = machine.succeed("certmgr -list -store mRoot")
    for name in ["Russian Trusted Root CA", "Russian Trusted Sub CA", "Минцифры России"]:
        assert name in roots, "missing " + name
    ca = machine.succeed("certmgr -list -store mCa")
    assert "Федеральная налоговая служба" in ca, "missing FNS intermediate"
    print("ROOTS=", int(machine.succeed("certmgr -list -store mRoot | grep -c '^Subject'").strip()),
          "CA=", int(machine.succeed("certmgr -list -store mCa | grep -c '^Subject'").strip()))
    machine.succeed("systemctl is-enabled cprocsp-crl-refresh.timer")

    machine.succeed("cp ${./fixtures/guc2022.crl} /tmp/guc.crl")
    out = refresh("guc|file:///tmp/guc.crl")
    assert "CPROCSP_CRL_OK: guc" in out, out
    crls = int(machine.succeed("certmgr -list -crl -store mCa | grep -c '^Issuer'").strip())
    assert crls >= 1, f"mCa has {crls} CRLs after refresh"

    out = refresh("guc|file:///tmp/guc.crl")
    assert "CPROCSP_CRL_SKIP: guc not newer" in out, out

    machine.succeed("echo '<html>captive portal</html>' > /tmp/bad.crl")
    out = refresh("guc|file:///tmp/bad.crl")
    assert "CPROCSP_CRL_SKIP: guc does not parse" in out, out
    crls_after = int(machine.succeed("certmgr -list -crl -store mCa | grep -c '^Issuer'").strip())
    assert crls_after == crls, f"bad CRL changed store: {crls} -> {crls_after}"
  '';
}
