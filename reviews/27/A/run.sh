#!/bin/bash
set -eu

export TMPDIR="$PWD"
timeout 35s ghc -v0 -threaded -outputdir . -i"$repo/quint-tlc/src" -i"$repo/interactive-process/src" Probe.hs Signal.c -optl-Wl,--wrap=killpg -o probe
timeout -k 1s 11s ./probe
