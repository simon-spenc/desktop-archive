#!/bin/bash
# desktop-archive.sh — sweep loose files off the Desktop into
#   ~/Documents/Desktop Archive/<YYYY-MM>/<Category>/
# where YYYY-MM is the file's own creation month. Folders are left alone.
# Never overwrites: name collisions get " (2)", " (3)", ... appended.
#
# Paths can be overridden for testing:
#   DESKTOP_ARCHIVE_SRC=/path/to/fake/desktop DESKTOP_ARCHIVE_DEST=/path/to/fake/archive ./desktop-archive.sh
set -u

SRC="${DESKTOP_ARCHIVE_SRC:-$HOME/Desktop}"
DEST="${DESKTOP_ARCHIVE_DEST:-}"
if [ -z "$DEST" ]; then
  # Location can be changed from the menu bar app; stored in com.simon.desktop-archive ArchivePath.
  DEST="$(defaults read com.simon.desktop-archive ArchivePath 2>/dev/null || true)"
  [ -z "$DEST" ] && DEST="$HOME/Documents/Desktop Archive"
fi
NOTIFY="${DESKTOP_ARCHIVE_NOTIFY:-}"
if [ -z "$NOTIFY" ]; then
  # Toggled in Settings; stored in com.simon.desktop-archive Notify. Default on.
  NOTIFY="$(defaults read com.simon.desktop-archive Notify 2>/dev/null || echo 1)"
fi
LOG="$DEST/archive.log"

mkdir -p "$DEST"

categorize() {
  # $1 = basename. Prints category folder name.
  local name="$1"
  local lower
  lower="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')"
  local ext="${lower##*.}"
  [ "$ext" = "$lower" ] && ext=""   # no extension

  case "$lower" in
    screenshot*|screen\ shot*|screen\ recording*|cleanshot*) echo "Screenshots"; return ;;
  esac

  case "$ext" in
    png|jpg|jpeg|gif|heic|heif|webp|svg|tif|tiff|bmp|psd|ai|sketch|fig) echo "Images" ;;
    mov|mp4|m4v|avi|mkv|webm) echo "Video" ;;
    mp3|m4a|wav|aiff|flac) echo "Audio" ;;
    pdf|doc|docx|ppt|pptx|xls|xlsx|key|numbers|pages|md|txt|rtf|csv|json|xml|yaml|yml) echo "Documents" ;;
    dmg|pkg|zip|tar|gz|tgz|bz2|xz|7z|rar) echo "Installers & Archives" ;;
    *) echo "Other" ;;
  esac
}

moved=0
skipped=0
now="$(date '+%Y-%m-%d %H:%M:%S')"

# Loop over loose, non-hidden files directly on the Desktop.
while IFS= read -r -d '' f; do
  base="$(basename "$f")"

  # Skip files still being downloaded / written.
  case "$base" in
    *.crdownload|*.download|*.part|*.partial|*.tmp) skipped=$((skipped+1)); continue ;;
  esac

  # Creation month (macOS stat: %SB = birth time).
  month="$(stat -f '%SB' -t '%Y-%m' "$f" 2>/dev/null)"
  [ -z "$month" ] && month="$(date '+%Y-%m')"

  cat="$(categorize "$base")"
  target_dir="$DEST/$month/$cat"
  mkdir -p "$target_dir"

  # Resolve collisions: "name (2).ext", "name (3).ext", ...
  target="$target_dir/$base"
  if [ -e "$target" ]; then
    stem="${base%.*}"; ext="${base##*.}"
    [ "$stem" = "$base" ] && ext=""     # no extension
    n=2
    while :; do
      if [ -n "$ext" ]; then cand="$target_dir/$stem ($n).$ext"; else cand="$target_dir/$stem ($n)"; fi
      [ -e "$cand" ] || break
      n=$((n+1))
    done
    target="$cand"
  fi

  if mv -n "$f" "$target"; then
    printf '%s\tMOVED\t%s\t->\t%s\n' "$now" "$base" "${target#$DEST/}" >> "$LOG"
    moved=$((moved+1))
  else
    printf '%s\tFAILED\t%s\n' "$now" "$base" >> "$LOG"
    skipped=$((skipped+1))
  fi
done < <(find "$SRC" -mindepth 1 -maxdepth 1 -type f ! -name '.*' -print0)

printf '%s\tRUN\tmoved=%d skipped=%d\n' "$now" "$moved" "$skipped" >> "$LOG"

if [ "$NOTIFY" = "1" ] && [ "$moved" -gt 0 ]; then
  osascript -e "display notification \"Moved $moved file(s) to $(basename "$DEST")\" with title \"Desktop Archive\"" >/dev/null 2>&1 || true
fi

echo "Desktop Archive: moved=$moved skipped=$skipped"
