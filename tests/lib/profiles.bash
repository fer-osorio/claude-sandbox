# lib/profiles.bash — the profile list as the committed config declares it.
#
# Tests that enumerate profiles read them from here rather than from a
# literal, so a profile added to or retired from config/config.sh is covered,
# or dropped, without editing each test (#189). Only the committed file is
# sourced: an operator's config.local.sh must never change what the suite
# asserts on. Engine-free, so a hostonly caller stays in its selection.

# Every declared profile, one per line, in declaration order.
declared_profiles() {
    bash -c 'set -eu; source "$1/config/config.sh"; printf "%s\n" "${PROFILES[@]}"' \
        _ "${SANDBOX_DIR:?declared_profiles needs SANDBOX_DIR}"
}

# Every declared profile except base, which the others build on.
declared_child_profiles() {
    declared_profiles | grep -vx base
}

# Every declared combination as "<name> <member> <member>...", one per line,
# in name order.
declared_combos() {
    bash -c 'set -eu; declare -A COMBOS=(); source "$1/config/config.sh"
             for n in "${!COMBOS[@]}"; do echo "$n ${COMBOS[$n]}"; done | sort' \
        _ "${SANDBOX_DIR:?declared_combos needs SANDBOX_DIR}"
}

# The command that shows a child profile's toolchain works, run inside its
# image by T-1 and, for every member, inside each combination by T-4.
# Fails for a profile with none, so T-4 cannot pass a member it never ran.
profile_smoke_command() {
    case "$1" in
        crypto) echo 'softhsm2-util --show-slots && p11-kit list-modules' ;;
        rust) echo 'd=$(mktemp -d) && cd "$d" && cargo new -q --vcs none smoke && cd smoke && cargo build -q --offline && ./target/debug/smoke && cargo clippy -q --offline && cargo fmt --check' ;;
        docs) echo 'd=$(mktemp -d) && cd "$d" && printf "%s\n" "\\documentclass{article}" "\\begin{document}" "Page one." "\\newpage" "Page two." "\\end{document}" > a.tex && latexmk -pdf -quiet a.tex > /dev/null && test -s a.pdf && printf "# Title\n\nText.\n" > a.md && pandoc a.md -o b.pdf && test -s b.pdf && echo "digraph { a -> b }" | dot -Tsvg > g.svg && test -s g.svg && echo "a -> b" > a.d2 && d2 a.d2 a.svg > /dev/null 2>&1 && test -s a.svg && printf "%s\n" "\\LaTeX is fine." > w.tex && chktex -q w.tex | grep -q "Warning 1 " && printf "MinAlertLevel = suggestion\n[*.md]\nBasedOnStyles = Vale\n" > .vale.ini && printf "# Title\n\nThis is is repeated.\n" > v.md && { vale --output=line v.md || true; } | grep -q "Vale.Repetition" && python3 -c "import matplotlib; matplotlib.use(\"Agg\"); import matplotlib.pyplot as p; p.plot([1, 2]); p.savefig(\"c.png\")" && test -s c.png && printf "flowchart TD\n  a --> b\n" > m.mmd && mmd-check m.mmd' ;;
        *) return 1 ;;
    esac
}
