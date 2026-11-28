#!/usr/bin/env bash
# Checks the release tarball as a consumer unpacks it, and fails on
# anything the README promises that the binary does not keep:
#
# - the binary loads nothing from the host but ld-linux-x86-64.so.2,
#   libc.so.6 and libm.so.6;
# - of the C library it asks no version above GLIBC_FLOOR, and no
#   GLIBC_PRIVATE; and it asks no version of libstdc++, the C++ ABI or
#   libgcc at all;
# - it runs, says which Verilator it is, and Verilates a small design,
#   as rules_verilator runs it (`--no-std`, no VERILATOR_ROOT) and as a
#   person does by hand (VERILATOR_ROOT naming the unpacked directory);
# - every license file in notices/ is beside it, and the GCC the notices
#   name is the GCC that built it.
#
#   check_dist.sh DIST_TAR_GZ
set -o errexit -o nounset -o pipefail
export LC_ALL=C

# The newest glibc a host must have, as the README says. A Verilator or
# runner image that raises it fails here, and the README changes with it.
GLIBC_FLOOR=2.38
# The GCC whose runtime notices are in notices/; see notices/README.
NOTICES_GCC_MAJOR=13

dist="$1"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

tar xzf "${dist}" -C "${work}"
bin="${work}/bin/verilator"
[ -x "${bin}" ] || fail "no executable bin/verilator in ${dist}"

# The licenses: every file the package ships, by the list of them in the
# tarball itself, and at least the two the README names.
[ -s "${work}/licenses/verilator/LICENSE" ] || fail "no licenses/verilator/LICENSE"
[ -s "${work}/licenses/gcc-COPYING.RUNTIME" ] || fail "no licenses/gcc-COPYING.RUNTIME"
count=0
while IFS= read -r -d '' f; do
  [ -s "${f}" ] || fail "empty license file ${f#"${work}"/}"
  count=$((count + 1))
done < <(find "${work}/licenses" -type f -print0)
echo "licenses: ${count} files, none empty"

readelf -d -W "${bin}" > "${work}/dynamic.txt"
cat "${work}/dynamic.txt"
needed="$(sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' "${work}/dynamic.txt")"
[ -n "${needed}" ] || fail "no NEEDED entry read from ${bin}"
while IFS= read -r lib; do
  case "${lib}" in
    ld-linux-x86-64.so.2 | libc.so.6 | libm.so.6) ;;
    *) fail "the binary loads ${lib} from the host" ;;
  esac
done <<< "${needed}"
echo "NEEDED: $(tr '\n' ' ' <<< "${needed}")"

# The versions it asks of each library, from the version-needs section
# only (`.gnu.version_r`), every name, numeric or not.
readelf -V -W "${bin}" > "${work}/versions.txt"
names="$(sed -n '/^Version needs section/,/^$/p' "${work}/versions.txt" | sed -n 's/.*Name: \([A-Za-z_][A-Za-z0-9_.]*\).*/\1/p' | grep -v '\.so' | sort -u)"
[ -n "${names}" ] || fail "no version needs read from ${bin}"
echo "versions asked for: $(tr '\n' ' ' <<< "${names}")"
glibc_top=""
while IFS= read -r name; do
  case "${name}" in
    GLIBC_PRIVATE) fail "the binary asks for GLIBC_PRIVATE" ;;
    GLIBC_[0-9]*)
      v="${name#GLIBC_}"
      glibc_top="$(printf '%s\n%s\n' "${glibc_top:-0}" "${v}" | sort -V | tail -n 1)" ;;
    GLIBC_*) ;;
    GLIBCXX_* | CXXABI_* | GCC_*) fail "the binary asks ${name} of the host" ;;
    *) fail "the binary asks for an unexpected version ${name}" ;;
  esac
done <<< "${names}"
[ -n "${glibc_top}" ] || fail "no GLIBC version read from ${bin}"
[ "$(printf '%s\n%s\n' "${glibc_top}" "${GLIBC_FLOOR}" | sort -V | tail -n 1)" = "${GLIBC_FLOOR}" ] ||
  fail "the binary needs GLIBC_${glibc_top}, above the stated GLIBC_${GLIBC_FLOOR}"
echo "highest GLIBC version: GLIBC_${glibc_top}, within GLIBC_${GLIBC_FLOOR}"

# The compiler that built it, from the binary's own .comment section.
comment="$(readelf -p .comment "${bin}")"
major="$(sed -n 's/.*GCC: (.*) \([0-9][0-9]*\)\..*/\1/p' <<< "${comment}" | sort -u)"
[ "${major}" = "${NOTICES_GCC_MAJOR}" ] ||
  fail "built by GCC ${major:-unknown}, but notices/ holds GCC ${NOTICES_GCC_MAJOR}'s runtime notices"
echo "built by GCC ${major}, whose runtime notices are in licenses/"

env -u VERILATOR_ROOT "${bin}" --version
cat > "${work}/counter.v" <<'V'
module counter (input clk, output reg [3:0] q);
  always @(posedge clk) q <= q + 4'd1;
endmodule
V
# As rules_verilator runs it.
env -u VERILATOR_ROOT "${bin}" --no-std --cc "${work}/counter.v" --Mdir "${work}/obj" --top-module counter
[ -s "${work}/obj/Vcounter.h" ] || fail "no Vcounter.h from the --no-std run"
# By hand, with its include tree named.
VERILATOR_ROOT="${work}" "${bin}" --cc "${work}/counter.v" --Mdir "${work}/obj2" --top-module counter
[ -s "${work}/obj2/Vcounter.h" ] || fail "no Vcounter.h from the VERILATOR_ROOT run"
echo "check_dist: the binary Verilates a counter both ways"
