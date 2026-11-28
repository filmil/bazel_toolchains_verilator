#!/usr/bin/env bash
# Checks the release tarball as a consumer would unpack it: the binary
# inside it loads nothing from the host but the C library, libm and the
# loader, it says which Verilator it is, and it Verilates a small design;
# and the licenses are beside it.
# It also prints the highest symbol version of each library the binary
# asks for, which is the oldest host that can run it.
#
#   check_dist.sh DIST_TAR_GZ
set -o errexit -o nounset -o pipefail
dist="$1"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
tar xzf "${dist}" -C "${work}"
bin="${work}/bin/verilator"
test -x "${bin}"
# The licenses travel with it (notices/README says which covers what).
for f in verilator/LICENSE verilator/LICENSES/Artistic-2.0.txt gcc-COPYING3 gcc-COPYING.RUNTIME README; do
  test -s "${work}/licenses/${f}"
done

readelf -d "${bin}" > "${work}/dynamic.txt"
cat "${work}/dynamic.txt"
# What the binary may load from the host; anything else fails the check.
allowed="ld-linux-x86-64.so.2 libc.so.6 libm.so.6"
needed="$(sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' "${work}/dynamic.txt")"
if [ -z "${needed}" ]; then
  echo "FAIL: no NEEDED entry read from ${bin}" >&2
  exit 1
fi
bad=""
for lib in ${needed}; do
  case " ${allowed} " in
    *" ${lib} "*) ;;
    *) bad="${bad} ${lib}" ;;
  esac
done
if [ -n "${bad}" ]; then
  echo "FAIL: the binary loads from the host:${bad}" >&2
  exit 1
fi
echo "NEEDED: ${needed//$'\n'/ } (allowed: ${allowed})"

readelf -V "${bin}" > "${work}/versions.txt"
for family in GLIBC GLIBCXX CXXABI GCC; do
  # None is an answer: with the C++ runtime linked in, the binary asks
  # for no GLIBCXX or CXXABI version at all.
  top="$({ grep -oE "Name: ${family}_[0-9.]+" "${work}/versions.txt" || true; } | sed 's/Name: //' | sort -uV | tail -n 1)"
  echo "highest ${family} version asked for: ${top:-none}"
done

"${bin}" --version
cat > "${work}/counter.v" <<'V'
module counter (input clk, output reg [3:0] q);
  always @(posedge clk) q <= q + 4'd1;
endmodule
V
VERILATOR_ROOT="${work}" "${bin}" --cc "${work}/counter.v" --Mdir "${work}/obj" --top-module counter
test -s "${work}/obj/Vcounter.h"
echo "check_dist: the binary Verilates a counter into ${work##*/}/obj/Vcounter.h"
