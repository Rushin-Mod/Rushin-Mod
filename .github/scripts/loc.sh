#!/usr/bin/env bash
# Counts lines of code across all repos owned by $OWNER and writes a
# ranked table into README.md between <!-- LOC:START --> and <!-- LOC:END -->.
# Needs: gh, git, jq, tokei. Env: GH_TOKEN, OWNER.
set -euo pipefail

OWNER="${OWNER:?OWNER not set}"
README="${README:-README.md}"
TOP="${TOP:-8}"          # languages shown before the rest go into "Other"
BAR_WIDTH="${BAR_WIDTH:-25}"
# Data, config and prose formats left out of the ranking (comma-separated, tokei names)
EXCLUDE_LANGS="${EXCLUDE_LANGS:-JSON,XML,YAML,TOML,Markdown,Plain Text,SVG,CSV,INI,ReStructuredText,Org,Text,TeX}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Every non-fork repo the owner has (private ones too if the token can see them)
mapfile -t REPOS < <(gh repo list "$OWNER" --source --limit 500 \
  --json nameWithOwner -q '.[].nameWithOwner' | grep -v -x "$OWNER/$OWNER" || true)
echo "Found ${#REPOS[@]} repos"

# 2. Shallow-clone them
for repo in "${REPOS[@]}"; do
  git clone -q --depth 1 "https://x-access-token:${GH_TOKEN}@github.com/${repo}.git" "$WORK/${repo#*/}" 2>/dev/null \
    || git clone -q --depth 1 "https://github.com/${repo}.git" "$WORK/${repo#*/}" \
    || echo "skip $repo (clone failed)"
done

# 3. Count. tokei skips .gitignore'd files; notebooks count only code-cell lines.
tokei --output json \
  --exclude node_modules --exclude dist --exclude vendor --exclude third_party \
  --exclude venv --exclude .venv --exclude '*.min.js' --exclude '*.min.css' \
  "$WORK" > "$WORK/tokei.json"

# 4. Total code lines per language: merge headers/JSX into their language,
#    fold embedded code (notebook cells) into the parent, drop data formats.
jq -r --arg ex "$EXCLUDE_LANGS" '
  ($ex | split(",")) as $exclude |
  {"C Header":"C", "C++ Header":"C++", "JSX":"JavaScript", "TSX":"TypeScript",
   "Jupyter Notebooks":"Jupyter Notebook"} as $merge |
  to_entries
  | map(select(.key != "Total"))
  | map({lang: ($merge[.key] // .key),
         code: (.value.code + ([(.value.children // {})[][] | .stats.code] | add // 0))})
  | map(select(.lang as $l | $exclude | index($l) | not))
  | group_by(.lang)
  | map({lang: .[0].lang, code: (map(.code) | add)})
  | map(select(.code > 0))
  | sort_by(-.code)
  | .[] | "\(.lang)\t\(.code)"
' "$WORK/tokei.json" > "$WORK/langs.tsv"

# 5. Format the table
awk -F'\t' -v top="$TOP" -v width="$BAR_WIDTH" -v repos="${#REPOS[@]}" '
  function commas(n,   s, out) { s = sprintf("%d", n); out = ""
    while (length(s) > 3) { out = "," substr(s, length(s) - 2) out; s = substr(s, 1, length(s) - 3) }
    return s out }
  function bar(p,   n, i, s) { n = int(p / 100 * width + 0.5); s = ""
    for (i = 0; i < width; i++) s = s (i < n ? "█" : "░"); return s }
  { lang[NR] = $1; code[NR] = $2; total += $2 }
  END {
    if (total == 0) exit 1
    printf "$ tokei ~/repos --sort code      # %s lines of code across %d repos\n\n", commas(total), repos
    for (i = 1; i <= NR; i++) {
      if (i <= top) { name = lang[i]; n = code[i] } else { other += code[i]; continue }
      p = 100 * n / total
      printf "%-18s %9s  %s  %5.1f%%\n", name, commas(n), bar(p), p
    }
    if (other > 0) { p = 100 * other / total; printf "%-18s %9s  %s  %5.1f%%\n", "Other", commas(other), bar(p), p }
  }' "$WORK/langs.tsv" > "$WORK/table.txt"

# 6. Only touch README if the numbers changed (keeps commit history clean)
current="$(awk '/<!-- LOC:START -->/{f=1;next} /<!-- LOC:END -->/{f=0} f' "$README" \
  | grep -v '^```' | grep -v '^<sub>' | sed '/^$/d' || true)"
if [[ "$current" == "$(sed '/^$/d' "$WORK/table.txt")" ]]; then
  echo "No change in line counts"; exit 0
fi

{
  echo '```text'
  cat "$WORK/table.txt"
  echo '```'
  echo "<sub>Lines of code (blank lines and comments excluded), updated $(TZ=Asia/Kolkata date '+%d %b %Y, %H:%M IST')</sub>"
} > "$WORK/block.md"

awk -v block="$WORK/block.md" '
  /<!-- LOC:START -->/ { print; while ((getline line < block) > 0) print line; skip = 1; next }
  /<!-- LOC:END -->/   { skip = 0 }
  !skip' "$README" > "$WORK/README.new"
mv "$WORK/README.new" "$README"
echo "README updated"
cat "$WORK/table.txt"