#!/bin/zsh
# Visual QA: launches Lumera in each staged scenario and captures ONLY Lumera's windows
# (by window ID) into Artifacts/VisualQA/. Usage: script/visual_qa.sh [app] [scenario[:extra-args]] ...
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${LUMERA_APP:-$ROOT/build/stage/Lumera.app}"
OUT="$ROOT/Artifacts/VisualQA"
LISTER="$ROOT/build/lumera_windows"
mkdir -p "$OUT"
[[ -x "$LISTER" ]] || swiftc -O "$ROOT/script/tools/lumera_windows.swift" -o "$LISTER"
DEFAULT=(welcome newDocument settings empty photo design painting vector layers adjust curves effects brushes text selectMask crop warp liquify video export imageSize permission "permissionDenied:-LumeraQAForceDenied YES" narrow fullscreen manyLayers compare generateShape help)
# Appearance and accessibility variants (simulated per launch; system settings are not changed)
# and the multilayer composition at several zoom levels.
VARIANTS=("welcome:-LumeraAppearance dark" "design:-LumeraAppearance dark" "adjust:-LumeraAppearance dark -LumeraQAIncreaseContrast YES"
          "photo:-LumeraQAIncreaseContrast YES" "design:-LumeraQAReduceTransparency YES" "effects:-LumeraAppearance dark -LumeraQAReduceTransparency YES"
          "settings:-LumeraQASettingsPane privacy" "settings:-LumeraQASettingsPane updates" "settings:-LumeraQASettingsPane diagnostics"
          "layers:-LumeraQAZoom 0.1" "layers:-LumeraQAZoom 0.5" "layers:-LumeraQAZoom 1" "layers:-LumeraQAZoom 4")
SCEN=("$@"); [[ ${#SCEN[@]} -eq 0 ]] && SCEN=("${DEFAULT[@]}" "${VARIANTS[@]}")
i=0
for entry in "${SCEN[@]}"; do
  name="${entry%%:*}"; extra=""; [[ "$entry" == *:* ]] && extra="${entry#*:}"
  tag="$name"; [[ -n "$extra" ]] && tag="$name$(echo "$extra" | sed -E 's/-LumeraAppearance dark/-dark/; s/-LumeraAppearance light//; s/-LumeraQAIncreaseContrast YES/-contrast/; s/-LumeraQAReduceTransparency YES/-opaque/; s/-LumeraQAForceDenied YES//; s/-LumeraQAZoom ([0-9.]+)/-zoom\1/; s/-LumeraQASettingsPane /-/; s/ //g')"
  # Appearance is pinned per capture (light unless the variant asks for dark), so results
  # don't depend on the Mac's current system appearance.
  [[ "$extra" == *LumeraAppearance* ]] || extra="$extra -LumeraAppearance light"
  i=$((i+1))
  pkill -x Lumera 2>/dev/null; sleep 0.8
  # -g: launch in the background so QA never steals keyboard focus from whoever is using the Mac.
  /usr/bin/open -g -n "$APP" --args -LumeraQAScenario "$name" -ApplePersistenceIgnoreState YES ${=extra}
  sleep ${QA_WAIT:-6}
  k=0
  while IFS=$'\t' read -r wid w h title; do
    [[ -z "$wid" || "$w" -lt 200 ]] && continue
    k=$((k+1))
    f=$(printf "%s/%02d-%s-%d.png" "$OUT" $i "$tag" $k)
    screencapture -x -o -l "$wid" "$f" && echo "$f"
  done < <("$LISTER")
done
pkill -x Lumera 2>/dev/null
