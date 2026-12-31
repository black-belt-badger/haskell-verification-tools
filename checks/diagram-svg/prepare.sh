#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
cd -P -- "${1:?pass an empty asset directory}"
mkdir fonts
curl -fsSL --proto '=https' --proto-redir '=https' --max-time 60 \
  https://repo.maven.apache.org/maven2/net/sourceforge/plantuml/plantuml/1.2025.4/plantuml-1.2025.4.jar -o plantuml.jar
curl -fsSL --proto '=https' --proto-redir '=https' --max-time 60 \
  https://github.com/dejavu-fonts/dejavu-fonts/releases/download/version_2_37/dejavu-fonts-ttf-2.37.tar.bz2 -o fonts.tar.bz2
sha256sum --check <<'DIGESTS'
1e7964277a6c3907c640af5d584364d42a2ec86aae7d608ea52d2f45fb281c13  plantuml.jar
fa9ca4d13871dd122f61258a80d01751d603b4d3ee14095d65453b4e846e17d7  fonts.tar.bz2
DIGESTS
for name in DejaVuSans DejaVuSans-Bold DejaVuSans-Oblique DejaVuSans-BoldOblique; do
  tar xOjf fonts.tar.bz2 "dejavu-fonts-ttf-2.37/ttf/$name.ttf" > "fonts/$name.ttf"
done
tar xOjf fonts.tar.bz2 dejavu-fonts-ttf-2.37/LICENSE > fonts/LICENSE
