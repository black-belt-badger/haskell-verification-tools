#!/bin/bash
set -eu

export TMPDIR="$PWD"
timeout 8s gcc -o hold hold.c
timeout 35s ghc -v0 -threaded -outputdir buffered-obj -i"$repo/quint-tlc/src" -i"$repo/interactive-process/src" Buffered.hs Signal.c -optl-Wl,--wrap=killpg -o buffered
timeout -k 1s 11s ./buffered
