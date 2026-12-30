#!/usr/bin/env bash
# Build the public CLI from its sdist, or supply an independently pinned binary.
set -euo pipefail
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
root=$(cd -P -- "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d -t markdown.XXXXXXXX)
work=$(cd -P -- "$work" && pwd)
trap 'rm -rf -- "$work"' EXIT
if (( $# == 1 )); then
  tool=$(realpath -- "$1")
elif (( $# == 0 )); then
  (cd "$root/haddock-bundles" && cabal sdist --ignore-project \
    --builddir="$work/build" --output-directory="$work")
  cd "$work"
  tar -xzf haddock-bundles-0.1.0.0.tar.gz
  sed 's/^packages: .*/packages: [haddock-bundles-0.1.0.0]/' "$root/stack.yaml" > stack.yaml
  cp "$root/stack.yaml.lock" .
  stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
  "${stack[@]}" build haddock-bundles
  tool=$("${stack[@]}" path --local-install-root)/bin/haddock-bundles
else
  echo "Usage: $0 [haddock-bundles-executable]" >&2
  exit 1
fi
cd "$work"
sha=41a6c83c393d2194fe6e1a9fba427a4803ba7dca
git init -q --bare hekate.git
git -C hekate.git fetch -q --depth=1 https://github.com/black-belt-badger/hekate.git "$sha"
test "$(git -C hekate.git rev-parse FETCH_HEAD)" = "$sha"
mkdir source archives bin
git -C hekate.git archive "$sha" | tar -xf - -C source
(cd source && cabal sdist hekate-{shared,client,server} triage --output-directory="$work/archives")
ln -s "$(command -v cmark-gfm)" bin/cmark-gfm
packages=(hekate-shared-0.1.0.0 hekate-client-0.1.0.0 hekate-server-0.1.0.0 triage-0.2.0.14)

# During verification only cmark-gfm is on PATH. Require the intended
# diagnostic, so a crash, timeout or setup failure cannot pass a refusal.
check() {
  timeout 15 env -i LC_ALL="$locale" PATH="$work/bin" "$tool" check-markdown "$@"
}
refuse() {
  local expected=$1 status=0
  shift
  check "$@" > "$work/out" 2> "$work/err" || status=$?
  if [[ $status != 1 || -s "$work/out" ]] || ! grep -Fq -- "$expected" "$work/err"; then
    echo "Expected '$expected' for $* (got exit $status)" >&2
    cat "$work/out" "$work/err" >&2
    exit 1
  fi
}
broken() {
  local dir=$1
  cp "$work/original" "$dir/README.md"
  printf '\n\n%s\n' "$2" >> "$dir/README.md"
  refuse "README.md: $3" "$dir"
  cp "$work/original" "$dir/README.md"
}

for locale in C C.utf8; do
  mkdir "$work/$locale"
  cd "$work/$locale"
  for name in "${packages[@]}"; do
    mkdir "$name"
    cd "$name"
    tar -xzf "$work/archives/$name.tar.gz"
    check "$name"
    # Remove a destination linked by the unmodified published README.
    case "$name" in
      hekate-shared-*) linked=src/Hekate/Shape.hs ;;
      hekate-client-*) linked=examples/Buyer.hs ;;
      hekate-server-*) linked=examples/Red.hs ;;
      triage-*) linked=app/Main.hs ;;
    esac
    mv "$name/$linked" held
    refuse "README.md: broken local link $linked" "$name"
    mv held "$name/$linked"
    cp "$name/README.md" "$work/original"
    broken "$name" $'[API][missing]\n\n[missing]: absent.md' 'broken local link absent.md'
    broken "$name" '![figure](missing.svg "Image")' 'broken local link missing.svg'
    broken "$name" '[heading](#no-such-heading)' 'missing anchor #no-such-heading'
    broken "$name" $'```bash\n# Shell comment\n```\n\n[comment](#shell-comment)' 'missing anchor #shell-comment'
    printf '\n\n**Setext** heading\n--------------\n\n[heading](#setext-heading)\n' >> "$name/README.md"
    check "$name" > /dev/null
    sibling=${packages[0]}
    if [[ $name == "$sibling" ]]; then sibling=${packages[1]}; fi
    tar -xzf "$work/archives/$sibling.tar.gz"
    test -f "$sibling/README.md"
    broken "$name" "[other](../$sibling/README.md)" "link outside root ../$sibling/README.md"
    cmp "$work/original" "$name/README.md"
    echo "PASS $locale $name, setext and six refusal controls"
    cd ..
  done

  mkdir -p 'Źródło test/docs' empty
  dir='Źródło test'
  cat > "$dir/docs/Żółć #1.MD" <<'EOF'
# Łódź

[home](../README.md#title)
[other](#łódź-1)
## Łódź
EOF
  printf '<a name="legacy"></a>\n' > "$dir/page.htm"
  printf '<svg xmlns="http://www.w3.org/2000/svg"><g id="dot"/></svg>\n' > "$dir/mark.svg"
  touch "$dir/100%20.txt"
  cat > "$dir/README.md" <<'EOF'
# Title
[page](docs/Żółć%20%231.MD?raw=1#%C5%82%C3%B3d%C5%BA)
[again](docs/%C5%BB%C3%B3%C5%82%C4%87%20%231.MD#łódź-1)
[dir](./docs/) [once](100%2520.txt)
[html](page.htm#legacy) ![icon](mark.svg#dot)
[skip](https://example.invalid/no.md#missing) [remote](//example.invalid/no)
[mail](mailto:user@example.invalid)
<a href=" README.md#title ">padded</a>
<a href="README.md" href="ignored.md">first attribute wins</a>
`[not a link](absent.md)`
EOF
  check "$dir"
  cp "$dir/README.md" "$work/original"
  broken "$dir" '[wrong](docs/Żółć%20%231.MD#łódź-2)' 'missing anchor'
  broken "$dir" '[outside](%2e%2e%2fempty)' 'link outside root'
  broken "$dir" '[absolute](%2Fetc%2Fhosts)' 'absolute local path'
  broken "$dir" '[absolute](///missing.md)' 'absolute local path'
  broken "$dir" '[empty](//#title)' 'absolute local path'
  broken "$dir" '<img src="//?raw=1">' 'absolute local path'
  broken "$dir" '<a href="missing.md" HREF="README.md">duplicate</a>' 'broken local link missing.md'
  broken "$dir" '<a href="README.md%20">literal space</a>' 'broken local link README.md%20'
  broken "$dir" '[file](file:///etc/hosts)' 'file URI'
  broken "$dir" '[null](README.md%00x)' 'NUL in link'
  broken "$dir" '[invalid](%FF)' 'invalid UTF-8 escape'
  broken "$dir" '[invalid](100%2520.txt#title)' 'unsupported fragment target'
  broken "$dir" '[invalid](docs/#title)' 'directory fragment'
  broken "$dir" '[invalid](README.md/)' 'broken local link'
  broken "$dir" '[invalid](absent/../README.md)' 'broken local link'
  broken "$dir" '[missing](mark.svg#missing)' 'missing anchor'
  printf '\n[bad](gone)\n' >> "$dir/docs/Żółć #1.MD"
  refuse 'docs/Żółć #1.MD: broken local link gone' "$dir"
  cp "$work/original" empty/input.txt
  refuse 'No Markdown files' empty
  refuse 'Expected an extracted directory' absent
  refuse 'Expected an extracted directory' empty/input.txt
  refuse 'Usage:' "$dir" empty
  refuse 'Usage:'
  mkdir special
  echo '# Special' > special/README.md
  for target in ../empty/input.txt ../empty . missing README.md; do
    ln -s "$target" special/link
    echo '[link](link)' >> special/README.md
    refuse 'Expected regular file or directory: link' special
    rm special/link
    echo '# Special' > special/README.md
  done
  mkfifo special/pipe.md
  refuse 'Expected regular file or directory: pipe.md' special
  rm special/pipe.md
  printf '\xff' > special/invalid.md
  refuse 'invalid UTF-8 Markdown' special
  rm special/invalid.md
  mv "$work/bin/cmark-gfm" "$work/render"
  refuse 'cmark-gfm' special
  printf '%s\n' '#!/bin/sh' 'echo "<p>partial output</p>"' 'exit 7' > "$work/bin/cmark-gfm"
  chmod +x "$work/bin/cmark-gfm"
  refuse 'cmark-gfm' special
  mv "$work/render" "$work/bin/cmark-gfm"
  echo "PASS $locale standalone link, encoding, containment and setup controls"
done
